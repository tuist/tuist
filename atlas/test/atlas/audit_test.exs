defmodule Atlas.AuditTest do
  use Atlas.DataCase, async: true
  use Mimic

  alias Atlas.Accounts
  alias Atlas.Audit
  alias Atlas.Audit.Activity
  alias Atlas.MCP.Proxy
  alias Atlas.MCP.Server
  alias Atlas.Repo
  alias Atlas.Users.User
  alias Atlas.UUIDv7

  test "records actor, interface, changed fields, and dashboard path from context operations" do
    user = insert_user!(%{email: "auditor@example.com", name: "Auditor"})

    {:ok, account} =
      Audit.with_context(%{actor: user, interface: "dashboard"}, fn ->
        Accounts.create_account(%{
          account_key: "audit:account",
          name: "Audit Account",
          segment: :prospect
        })
      end)

    activity = Repo.get_by!(Activity, action: "account.created")

    assert activity.actor_id == user.id
    assert activity.actor_email == "auditor@example.com"
    assert activity.actor_name == "Auditor"
    assert activity.interface == "dashboard"
    assert activity.target_type == "account"
    assert activity.target_id == account.id
    assert activity.target_label == "Audit Account"
    assert activity.metadata["path"] == "/commercial/sales/accounts/#{account.id}"
    assert activity.metadata["changed"]["name"] == "Audit Account"
  end

  # The action already happened when it is recorded, so caller-written text must
  # not make the insert raise.
  test "records an event whose label or target is too long or holds a NUL" do
    metadata = %{"note" => "a\0b", "nested" => [%{"k" => "ran", "k\0" => "decoy"}], "count" => 1}

    assert :ok =
             Audit.record("test.recorded", %{
               target_label: String.duplicate("e\u0301", 200),
               target_id: String.duplicate("a", 256),
               metadata: metadata
             })

    activity = Repo.get_by!(Activity, action: "test.recorded")
    # Cut between characters: a 128th would end in a bare "e" at code point 255.
    assert activity.target_label == String.duplicate("e\u0301", 127)
    assert activity.target_id == String.duplicate("a", 255)

    assert %{"note" => "a\uFFFDb", "nested" => [%{"k" => "ran", "k\uFFFD" => "decoy"}], "count" => 1} =
             activity.metadata

    # One character of 300 code points still leaves a label.
    label = "a" <> String.duplicate("\u0301", 299)
    assert {:ok, activity} = Audit.log("test.recorded", %{interface: "system", target_label: label})
    assert length(String.codepoints(activity.target_label)) == 255
  end

  # An MCP request body can hold over a million of them.
  test "replaces many NULs without a heap that grows with their number" do
    text = String.duplicate("\0", 1_333_000)

    {pid, ref} =
      spawn_monitor(fn ->
        # In words, so 8 MB.
        Process.flag(:max_heap_size, %{size: 1_000_000, kill: true, error_logger: false})
        attrs = %{action: "test.recorded", interface: "system", metadata: %{"note" => text}}
        changeset = Activity.changeset(%Activity{}, attrs)
        exit({:replaced, changeset.changes.metadata["note"] == String.duplicate("\uFFFD", 1_333_000)})
      end)

    assert_receive {:DOWN, ^ref, :process, ^pid, {:replaced, true}}, 5_000
  end

  # Operators read customer accounts through proxied Tuist tools without a
  # grant, so this row is the record of what they looked at.
  test "records proxied tool calls with the caller and arguments" do
    user = insert_user!(%{email: "operator@tuist.dev", name: "Operator"})
    conn = %{assigns: %{current_user: user}}
    arguments = %{"account_handle" => "acme", "project_handle" => "app"}

    expect(Proxy, :call_hoisted_tool, fn ^conn, "tuist__get_project", ^arguments ->
      {:ok, %{"content" => [%{"type" => "text", "text" => "ok"}]}}
    end)

    Server.handle_message(conn, %{
      "jsonrpc" => "2.0",
      "id" => 1,
      "method" => "tools/call",
      "params" => %{"name" => "tuist__get_project", "arguments" => arguments}
    })

    activity = Repo.get_by!(Activity, action: "mcp.tool_called")

    assert activity.actor_id == user.id
    assert activity.interface == "mcp"
    assert activity.target_id == "tuist__get_project"
    assert activity.metadata["arguments"] == arguments
    assert activity.metadata["status"] == "ok"
  end

  test "normalizes string-keyed attrs and serializes dashboard paths" do
    assert {:ok, activity} =
             Audit.log("document.uploaded", %{
               "interface" => "mcp",
               "target_type" => "document",
               "target_id" => "document-id",
               "target_label" => "Document",
               "metadata" => %{"source" => "test"}
             })

    assert activity.interface == "mcp"
    assert activity.metadata["source"] == "test"
    assert activity.metadata["path"] == "/library/documents/document-id"

    assert Audit.serialize(activity).target.path == "/library/documents/document-id"
  end

  test "merges context metadata into recorded activity metadata" do
    Audit.with_context(%{interface: "slack", metadata: %{"slack_channel_id" => "C_LEADERSHIP"}}, fn ->
      Audit.record("test.action", %{
        target_type: "test",
        target_id: "target-id",
        metadata: %{"status" => "ok"}
      })
    end)

    activity = Repo.get_by!(Activity, action: "test.action")

    assert activity.metadata["slack_channel_id"] == "C_LEADERSHIP"
    assert activity.metadata["status"] == "ok"
  end

  test "does not invent dashboard paths for resources without dashboard surfaces" do
    assert is_nil(Audit.resource_path("brief", "brief-id"))
    assert is_nil(Audit.resource_path("brief_item", "item-id", %{"brief_id" => "brief-id"}))
    assert is_nil(Audit.resource_path("product_trace", "trace-id"))
  end

  test "extracts audit metadata from agent claims" do
    assert Audit.claim_metadata(%{
             "slack_agent" => "conversation",
             "slack_channel_id" => "C_LEADERSHIP",
             "unrelated" => "ignored"
           }) == %{
             "slack_agent" => "conversation",
             "slack_channel_id" => "C_LEADERSHIP"
           }
  end

  test "filters activities with pagination metadata" do
    {:ok, _activity} =
      Audit.log("account.updated", %{
        interface: "dashboard",
        actor_email: "alice@example.com",
        target_type: "account",
        target_id: "account-1"
      })

    {:ok, _activity} =
      Audit.log("blog_post_idea.created", %{
        interface: "slack",
        actor_email: "bob@example.com",
        target_type: "blog_post_idea",
        target_id: "idea-1"
      })

    {activities, meta} = Audit.list_activities(interface: "slack", query: "bob", page_size: 1)

    assert Enum.map(activities, & &1.action) == ["blog_post_idea.created"]
    assert meta.current_page == 1
    assert meta.page_size == 1
    assert meta.total_count == 1
    refute meta.has_next_page?

    {activities, _meta} = Audit.list_activities(exclude_interface: "dashboard")

    assert Enum.map(activities, & &1.action) == ["blog_post_idea.created"]
  end

  test "keeps nil and boolean metadata values as they are instead of stringifying them" do
    delivery_id = UUIDv7.generate()

    Audit.record("gtm_delivery.delivered", %{
      interface: "worker",
      target_type: "gtm_delivery",
      target_id: delivery_id,
      target_label: "recipient@example.com",
      metadata: %{
        audience_id: nil,
        broadcast_id: nil,
        kind: "direct",
        error: nil,
        opened: false
      }
    })

    activity = Repo.get_by!(Activity, action: "gtm_delivery.delivered", target_id: delivery_id)

    assert Map.fetch!(activity.metadata, "audience_id") == nil
    assert Map.fetch!(activity.metadata, "broadcast_id") == nil
    assert Map.fetch!(activity.metadata, "error") == nil
    assert Map.fetch!(activity.metadata, "opened") == false
    assert activity.metadata["kind"] == "direct"

    refute Map.has_key?(activity.metadata, "path")
    assert is_nil(Audit.serialize(activity).target.path)
  end

  test "builds an audience path only from an audience id that is a uuid" do
    audience_id = UUIDv7.generate()

    assert Audit.resource_path("gtm_delivery", "delivery-id", %{"audience_id" => audience_id}) ==
             "/outbound/email/audiences/#{audience_id}"

    assert Audit.resource_path("gtm_broadcast", "broadcast-id", %{audience_id: audience_id}) ==
             "/outbound/email/audiences/#{audience_id}"

    assert is_nil(Audit.resource_path("gtm_delivery", "delivery-id", %{"audience_id" => "nil"}))
    assert is_nil(Audit.resource_path("gtm_delivery", "delivery-id", %{"audience_id" => nil}))
    assert is_nil(Audit.resource_path("gtm_delivery", "delivery-id", %{}))
    assert is_nil(Audit.resource_path("gtm_broadcast", "broadcast-id", %{"audience_id" => "../../admin/users"}))
  end

  defp insert_user!(attrs) do
    defaults = %{
      email: "user-#{System.unique_integer([:positive])}@tuist.dev",
      name: "Test User"
    }

    %User{}
    |> User.changeset(Map.merge(defaults, attrs))
    |> Repo.insert!()
  end
end
