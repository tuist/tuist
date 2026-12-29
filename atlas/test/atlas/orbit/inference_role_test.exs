defmodule Atlas.Orbit.InferenceRoleTest do
  # These tests assign and reassign the singleton Orbit role.
  # credo:disable-for-next-line Credo.Check.Warning.AsyncTests
  use AtlasWeb.ConnCase, async: false
  use Mimic

  import Atlas.OrbitFixtures
  import Phoenix.LiveViewTest

  alias Atlas.Inference
  alias Atlas.Inference.Usage
  alias Atlas.LLMs.Connections
  alias Atlas.LLMs.LocalTransport
  alias Atlas.LLMs.PersonalTransport
  alias Atlas.LLMs.PlugAdapter
  alias Atlas.Repo

  test "personal inference falls back only to the configured Orbit role after a personal provider rejection" do
    actor = user_fixture()
    {:ok, _} = Connections.connect_claude(actor, "sk-ant-oat01-" <> String.duplicate("actor", 12))
    {profile, token} = orbit_profile_fixture()
    test_pid = self()

    expect(Req, :post, fn _opts ->
      send(test_pid, :personal_attempted)
      {:ok, %{status: 401, body: "private rejection"}}
    end)

    Inference.put_process_config(
      providers: %{profile.upstream_provider => %{base_url: "https://provider.example/v1", api_key: "system-secret"}},
      request: fn options ->
        send(test_pid, {:system_attempted, options[:json]["model"]})
        refute JSON.encode!(options[:json]) =~ "opaque-personal-state"
        refute Enum.any?(options[:json]["messages"], &Map.has_key?(&1, "reasoning_details"))
        {:ok, %Req.Response{status: 200, body: completion(%{"role" => "assistant", "content" => "Fallback reply"})}}
      end
    )

    on_exit(&Inference.delete_process_config/0)

    response =
      Plug.Test.conn(
        :post,
        "/chat/completions",
        JSON.encode!(%{
          "messages" => [
            %{"role" => "user", "content" => "Hi"},
            %{
              "role" => "assistant",
              "content" => "Previous answer",
              "reasoning_details" => [
                %{"format" => "atlas-codex-v1", "item" => %{"encrypted_content" => "opaque-personal-state"}}
              ]
            },
            %{"role" => "user", "content" => "Continue"}
          ]
        })
      )
      |> PersonalTransport.call(user_id: actor.id)

    assert response.status == 200
    assert_receive :personal_attempted
    assert_receive {:system_attempted, "example"}
    assert Repo.get_by!(Usage, token_id: token.id).model_binding_id == profile.id
    refute response.resp_body =~ "private rejection"
  end

  test "the Orbit role is a singleton with its own token and no output cap" do
    {first, token} = orbit_profile_fixture()
    assert token.atlas_role == "orbit"
    assert {:ok, binding, _token} = Inference.fetch_atlas_role(:orbit)
    assert binding.id == first.id

    {second, _token} = orbit_profile_fixture()
    refute Repo.reload!(first).atlas_orbit
    assert {:ok, %{id: id}, _} = Inference.fetch_atlas_role(:orbit)
    assert id == second.id

    body = %{"max_tokens" => 4_096}
    assert Inference.cap_atlas_inference_output(token, body) == body
  end

  test "an explicit role never falls back to another role's profile", %{conn: conn} do
    unique = System.unique_integer([:positive])
    {:ok, provider} = Inference.create_provider(%{key: "fallback-#{unique}", base_url: "https://provider.example/v1"})

    {:ok, inference_profile} =
      Inference.create_profile(%{
        name: "general-#{unique}",
        upstream_provider: provider.key,
        upstream_model: "example",
        atlas_inference: true
      })

    {:ok, _} = Inference.ensure_atlas_token(inference_profile, :inference)
    refute Inference.atlas_role_configured?(:orbit)

    response =
      conn
      |> Map.put(:path_info, ["chat", "completions"])
      |> Map.put(:body_params, %{"model" => "x", "messages" => []})
      |> LocalTransport.call(role: :orbit)

    assert response.status == 503
    assert response.resp_body =~ "atlas_orbit"
  end

  test "a request body over 8 MB is refused instead of crashing" do
    options = PlugAdapter.http_options({LocalTransport, role: :orbit})

    for {bytes, status} <- [{8_000_000, 503}, {8_000_001, 413}] do
      body = JSON.encode!(%{"messages" => ""})
      body = String.replace(body, ~s(""), ~s("#{String.duplicate("a", bytes - byte_size(body))}"))

      response = Req.post!([url: "http://atlas.internal/chat/completions", body: body, retry: false] ++ options)

      assert response.status == status
      assert %{"error" => %{"message" => _}} = response.body
    end
  end

  test "requests for the Orbit role relay through its own profile and record usage", %{conn: conn} do
    {profile, token} = orbit_profile_fixture()
    test_pid = self()

    Inference.put_process_config(
      providers: %{profile.upstream_provider => %{base_url: "https://provider.example/v1", api_key: "secret"}},
      request: fn options ->
        send(test_pid, {:upstream, options[:json]["model"]})
        {:ok, %Req.Response{status: 200, body: completion(%{"role" => "assistant", "content" => "hi"})}}
      end
    )

    on_exit(&Inference.delete_process_config/0)

    response =
      conn
      |> Map.put(:path_info, ["chat", "completions"])
      |> Map.put(:body_params, %{
        "model" => "atlas-orbit",
        "messages" => [%{"role" => "user", "content" => "hi"}]
      })
      |> LocalTransport.call(role: :orbit)

    assert response.status == 200
    assert_receive {:upstream, "example"}
    assert Repo.get_by!(Usage, token_id: token.id).model_binding_id == profile.id
  end

  test "in-process requests reach the provider with the body the caller sent" do
    {profile, _token} = orbit_profile_fixture()
    {:ok, profile} = Inference.update_profile(profile, %{atlas_inference: true, atlas_embedding: true})
    for role <- [:inference, :embedding], do: {:ok, _token} = Inference.ensure_atlas_token(profile, role)
    test_pid = self()

    Inference.put_process_config(
      providers: %{profile.upstream_provider => %{base_url: "https://provider.example/v1", api_key: "secret"}},
      request: fn options ->
        send(test_pid, {:upstream, options[:json]})
        {:ok, %Req.Response{status: 200, body: %{"ok" => true}}}
      end
    )

    on_exit(&Inference.delete_process_config/0)

    # Plug's own JSON parser refuses bodies over 1MB.
    large = String.duplicate("a", 1_500_000)

    for {path, opts, body} <- [
          {"chat/completions", [], %{"messages" => [%{"role" => "user", "content" => "hi"}]}},
          {"chat/completions", [role: :orbit], %{"messages" => [%{"role" => "user", "content" => large}]}},
          {"embeddings", [], %{"input" => ["hi"]}}
        ] do
      response =
        [url: "http://atlas-local/#{path}", json: body]
        |> Keyword.merge(PlugAdapter.http_options({LocalTransport, opts}))
        |> Req.post!()

      assert response.status == 200
      assert_received {:upstream, sent}
      assert sent["model"] == "example"
      assert Map.take(sent, Map.keys(body)) == body
    end
  end

  test "administrators assign the Orbit role from the profile page", %{conn: conn} do
    unique = System.unique_integer([:positive])
    {:ok, provider} = Inference.create_provider(%{key: "admin-#{unique}", base_url: "https://provider.example/v1"})

    {:ok, profile} =
      Inference.create_profile(%{name: "admin-#{unique}", upstream_provider: provider.key, upstream_model: "example"})

    {conn, _user} = log_in_user(conn, %{role: :executive})
    {:ok, view, _html} = live(conn, "/admin/inference/profiles/#{profile.id}")

    render_click(view, "set_atlas_role", %{"role" => "orbit", "enabled" => "true"})

    assert Repo.reload!(profile).atlas_orbit
    assert Inference.atlas_role_configured?(:orbit)
    assert render(view) =~ "Orbit"
  end
end
