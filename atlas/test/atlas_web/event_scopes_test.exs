defmodule AtlasWeb.EventScopesTest do
  use AtlasWeb.ConnCase, async: true

  import Ecto.Query
  import Phoenix.LiveViewTest

  alias Atlas.Authorization
  alias Atlas.Authorization.Roles
  alias Atlas.Documents.Document
  alias Atlas.GTM
  alias Atlas.GTM.Broadcast
  alias Atlas.Inbox
  alias Atlas.Inbox.EmailParser
  alias Atlas.Licenses.License
  alias Atlas.MCP.ToolCase
  alias Atlas.Repo
  alias Atlas.Support
  alias Atlas.Support.Workers.DeliverReply
  alias Atlas.Users
  alias AtlasWeb.EventScopes
  alias AtlasWeb.ProjectLive.Alerts
  alias AtlasWeb.ProjectLive.Show

  # `ProjectLive.Alerts` handles its events through a hook on the project page.
  @hooks %{Show => [Alerts]}

  test "every event a dashboard page handles is classified, and every classified event exists" do
    handled =
      for view <- dashboard_views(), module <- [view | Map.get(@hooks, view, [])], event <- handled_events(module) do
        {view, event}
      end

    classified = for {view, name, _requirement} <- EventScopes.all(), do: {view, name}

    assert Enum.sort(Enum.uniq(handled) -- classified) == []
    assert Enum.sort(classified -- handled) == []

    requirements =
      for {_view, _name, scopes} <- EventScopes.all(), not is_atom(scopes), uniq: true, do: List.wrap(scopes)

    assert List.flatten(requirements) -- Authorization.all_scopes() == []
    assert Enum.all?(requirements, fn scopes -> Enum.any?(scopes, &String.ends_with?(&1, ":write")) end)
  end

  test "an event nobody classified is refused", %{conn: conn} do
    {conn, _user} = log_in_user(conn, %{role: :executive})
    {:ok, view, _html} = live(conn, ~p"/tasks")

    assert render_click(view, "drop_everything") =~ "This action is not available."

    view |> element("#flash-refused [data-part='dismiss-refusal']") |> render_click()
    refute has_element?(view, "#flash-refused")
    assert render_click(view, "drop_everything") =~ "This action is not available."
  end

  test "sending a broadcast needs gtm:write", %{conn: conn} do
    {:ok, audience} = GTM.create_email_audience(%{name: "Customers"})
    {:ok, subscriber} = GTM.create_email_subscriber(%{email: "customer@example.com", source: "dashboard"})
    {:ok, _membership} = GTM.add_email_audience_subscriber(audience, subscriber)

    for scopes <- [[], ["gtm:read"]] do
      {conn, _user} = log_in_user(conn, %{scopes: scopes})
      {:ok, view, _html} = live(conn, ~p"/outbound/email/audiences/#{audience.id}")

      assert render_submit(view, "queue_broadcast", %{
               "broadcast" => %{
                 "subject" => "Reset your password",
                 "body_markdown" => "Click here.",
                 "from_name" => "Tuist",
                 "from_email" => "security@tuist.dev",
                 "reply_to_email" => "someone@example.com"
               }
             }) =~ "gtm:write"
    end

    assert Repo.aggregate(Broadcast, :count) == 0
  end

  test "replying to a customer needs support:write", %{conn: conn} do
    thread = support_thread!()

    for scopes <- [[], ["support:read"]] do
      {conn, _user} = log_in_user(conn, %{scopes: scopes})
      {:ok, view, _html} = live(conn, ~p"/commercial/support/#{thread.id}")

      assert render_submit(view, "submit_composer", %{"composer" => %{"body" => "Pay here.", "reply_all" => "false"}}) =~
               "support:write"

      render_click(view, "set_status", %{"status" => "resolved"})
    end

    refute Repo.exists?(from job in Oban.Job, where: job.worker == ^inspect(DeliverReply))
    assert Repo.reload!(thread).status == thread.status
  end

  test "admin:read cannot grant itself a role or edit one", %{conn: conn} do
    {conn, user} = log_in_user(conn, %{scopes: ["admin:read"]})
    executive = Roles.ensure_executive_role!()
    [own_role] = Roles.list_roles_for_user(user)

    {:ok, view, _html} = live(conn, ~p"/admin/users")

    assert render_submit(view, "save_user_roles", %{
             "user_id" => user.id,
             "role_ids" => %{executive.slug => executive.id}
           }) =~ "admin:write"

    {:ok, view, _html} = live(conn, ~p"/admin/roles/#{own_role.id}")
    render_click(view, "toggle_scope", %{"scope" => "admin:write"})
    render_submit(view, "save", %{"role" => %{"name" => own_role.name, "slug" => own_role.slug}})

    assert Users.scopes_for(user) == ["admin:read"]
  end

  test "admin:read cannot add an inference provider", %{conn: conn} do
    {conn, _user} = log_in_user(conn, %{scopes: ["admin:read"]})
    {:ok, view, _html} = live(conn, ~p"/admin/inference/providers")

    assert render_submit(view, "create_provider", %{"provider" => %{}}) =~ "inference:write"
  end

  test "licenses:read cannot issue a license", %{conn: conn} do
    account = ToolCase.insert_account!(%{segment: :customer})
    {conn, _user} = log_in_user(conn, %{scopes: ["licenses:read"]})
    {:ok, view, _html} = live(conn, ~p"/commercial/sales/licenses")

    expires_on = Date.utc_today() |> Date.add(180) |> Date.to_iso8601()

    assert render_submit(view, "create_license", %{
             "license" => %{"account_id" => account.id, "expires_on" => expires_on}
           }) =~ "licenses:write"

    refute Repo.exists?(License)
  end

  test "documents:read cannot store a file through the upload callback", %{conn: conn} do
    {conn, _user} = log_in_user(conn, %{scopes: ["documents:read"]})
    {:ok, view, _html} = live(conn, ~p"/library/documents")

    view
    |> file_input("#documents-upload-form", :document, [%{name: "a.txt", content: "hello", type: "text/plain"}])
    |> render_upload("a.txt")

    assert render(view) =~ "documents:write"
    refute Repo.exists?(Document)
  end

  test "losing a role stops writes on a page that is already open", %{conn: conn} do
    {conn, user} = log_in_user(conn, %{scopes: ["gtm:write"]})
    {:ok, view, _html} = live(conn, ~p"/outbound/email")
    {:ok, _roles} = Roles.set_user_roles(user, [])

    assert render_submit(view, "create_audience", %{"audience" => %{"name" => "Late"}}) =~ "gtm:write"
    assert {[], _meta} = GTM.list_email_audiences()
  end

  defp dashboard_views do
    for %{metadata: %{phoenix_live_view: {view, _action, _opts, %{extra: extra}}}} <- AtlasWeb.Router.__routes__(),
        Enum.any?(List.wrap(extra[:on_mount]), &match?(%{id: {AtlasWeb.LayoutLive, _}}, &1)),
        uniq: true,
        do: view
  end

  # The names a module's `handle_event/3` clauses match, with a prefix match as `prefix*`.
  # Catch-all clauses match a variable and name no event.
  defp handled_events(module) do
    {_ast, events} =
      module.module_info(:compile)[:source]
      |> to_string()
      |> File.read!()
      |> Code.string_to_quoted!()
      |> Macro.prewalk([], fn
        {kind, _, [head | _]} = node, events when kind in [:def, :defp] -> {node, event_names(head) ++ events}
        node, events -> {node, events}
      end)

    Enum.uniq(events)
  end

  defp event_names({:when, _, [head | _guards]}), do: event_names(head)
  defp event_names({:handle_event, _, [name, _params, _socket]}) when is_binary(name), do: [name]

  defp event_names({:handle_event, _, [{:<>, _, [prefix, _rest]}, _params, _socket]}) when is_binary(prefix),
    do: [prefix <> "*"]

  defp event_names(_head), do: []

  defp support_thread! do
    from = "event-scopes-#{System.unique_integer([:positive])}@example.com"

    raw = """
    Message-ID: <#{from}>
    From: Customer <#{from}>
    To: contact@tuist.dev
    Subject: Dashboard

    Please help.
    """

    {:ok, email} = Inbox.persist_inbound(raw, envelope: %{"from" => from, "to" => "contact@tuist.dev"})
    {:ok, %{thread: thread}} = Support.ingest_inbound(EmailParser.parse(raw), email.id)
    thread
  end
end
