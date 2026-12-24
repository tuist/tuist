defmodule TuistWeb.API.WorkspaceCapabilitiesControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  import ExUnit.CaptureLog

  alias Boruta.Ecto.Token
  alias Tuist.FeatureFlags
  alias Tuist.OAuth.Clients
  alias Tuist.OAuth.TokenGenerator
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.ProviderEnvironment
  alias Tuist.Sandboxes.Sandbox
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.VCSFixtures
  alias TuistWeb.API.WorkspaceCapabilitiesController
  alias TuistWeb.Authentication

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])
    {:ok, client} = Clients.create_client(%{redirect_uris: ["https://luft.invalid/callback"], name: "capability"})
    stub(Clients, :luft_server_client_id, fn -> client.id end)
    stub(FeatureFlags, :luft_enabled?, fn _ -> true end)
    stub(FeatureFlags, :sandboxes_enabled?, fn _ -> true end)
    stub(FeatureFlags, :organization_luft_enabled?, fn _ -> true end)
    stub(Authentication, :oauth_user, fn _ -> user end)
    %{user: user, client: client, sandbox: workspace(user.account)}
  end

  test "only a configured scoped Luft grant can use capabilities", c do
    body = %{"operation" => "show", "sandbox_id" => c.sandbox.id}

    assert %{"result" => %{"id" => id}} =
             c |> request(oauth(c, "luft:app account:sandboxes:write"), body) |> json_response(200)

    assert id == c.sandbox.id
    assert request(c, oauth(c, "luft:app"), body).status == 404
    assert request(c, oauth(c, "account:sandboxes:write"), body).status == 404
    bearer = oauth(c, "luft:app account:sandboxes:write")
    Token |> Repo.get_by!(value: bearer) |> Ecto.Changeset.change(revoked_at: DateTime.utc_now()) |> Repo.update!()
    assert request(c, bearer, body).status == 404
    {:ok, foreign} = Clients.create_client(%{redirect_uris: ["https://foreign.invalid/callback"], name: "foreign"})
    assert request(c, oauth(%{c | client: foreign}, "luft:app account:sandboxes:write"), body).status == 404
  end

  test "fresh account membership and active user state override stale authentication", c do
    bearer = oauth(c, "luft:app account:sandboxes:write")
    stranger = AccountsFixtures.user_fixture(preload: [:account])
    foreign = Repo.insert!(%Sandbox{account_id: stranger.account.id, state: :running})
    assert request(c, bearer, %{"operation" => "show", "sandbox_id" => foreign.id}).status == 409
    Repo.update!(Ecto.Changeset.change(c.user, active: false))
    assert request(c, bearer, %{"operation" => "show", "sandbox_id" => c.sandbox.id}).status == 404
  end

  test "a member allowed to manage organization settings reaches neither workspaces nor repositories", c do
    organization = AccountsFixtures.organization_fixture(preload: [:account])
    :ok = Tuist.Accounts.add_user_to_organization(c.user, organization, role: :user)
    AccountsFixtures.grant_role_permissions(organization, :user, ["account:organization:write"])
    workspace = workspace(organization.account)
    handle = organization.account.name

    for {scope, body} <- [
          {"account:sandboxes:write", %{"operation" => "show", "sandbox_id" => workspace.id}},
          {"account:repositories:read", %{"operation" => "repositories"}}
        ] do
      bearer = oauth(c, "luft:app #{scope}")
      assert c |> request(bearer, body, handle) |> json_response(409) == %{"code" => "forbidden"}
    end

    # The same request succeeds for an administrator.
    {:ok, _} = Tuist.Accounts.update_user_role_in_organization(c.user, organization, :admin)
    show = %{"operation" => "show", "sandbox_id" => workspace.id}
    assert c |> request(oauth(c, "luft:app account:sandboxes:write"), show, handle) |> json_response(200)
  end

  test "repository listing is exposed only to the repository-read grant", c do
    VCSFixtures.github_app_installation_fixture(account: c.user)

    stub(Tuist.GitHub.Client, :list_installation_repositories, fn _, _ ->
      {:ok,
       %{
         meta: %{next_url: nil},
         repositories: [%{full_name: "tuist/repository", default_branch: "main", size: 42, secret: "not exposed"}]
       }}
    end)

    assert %{"result" => [%{"full_name" => "tuist/repository", "default_branch" => "main", "size" => 42} = repository]} =
             c
             |> request(oauth(c, "luft:app account:repositories:read"), %{"operation" => "repositories"})
             |> json_response(200)

    refute Map.has_key?(repository, "secret")
    assert request(c, oauth(c, "luft:app account:sandboxes:write"), %{"operation" => "repositories"}).status == 404
  end

  test "residency release is account scoped and compare-and-swap; unknown writes never succeed", c do
    bearer = oauth(c, "luft:app account:sandboxes:write")
    sandbox = Repo.update!(Ecto.Changeset.change(c.sandbox, residency_work_id: "replacement"))
    assert request(c, bearer, %{"operation" => "release", "sandbox_id" => sandbox.id, "work_id" => "old"}).status == 200
    assert Repo.reload!(sandbox).residency_work_id == "replacement"
    assert request(c, bearer, %{"operation" => "ship", "head_sha" => String.duplicate("a", 40)}).status == 409
    assert request(c, bearer, %{"operation" => "show", "sandbox_id" => sandbox.id, "extra" => true}).status == 409

    assert request(c, bearer, %{"operation" => "exec", "sandbox_id" => sandbox.id, "argv" => [], "timeout_ms" => 0}).status ==
             409

    command = %{"operation" => "command_read", "sandbox_id" => sandbox.id, "command_id" => Ecto.UUID.generate()}
    assert request(c, bearer, Map.put(command, "stdout_offset", 9_223_372_036_854_775_808)).status == 409
    assert request(c, bearer, Map.put(command, "extra", "not admitted")).status == 409
  end

  test "capabilities never reach a member's sandbox or a legacy thread's sandbox", c do
    organization = AccountsFixtures.organization_fixture(creator: c.user, preload: [:account])
    account = organization.account |> Ecto.Changeset.change(sandbox_creator_only_access: true) |> Repo.update!()
    member = AccountsFixtures.user_fixture()
    :ok = Tuist.Accounts.add_user_to_organization(member, organization, role: :user)
    member_sandbox = Repo.insert!(%Sandbox{account_id: account.id, state: :running, created_by_user_id: member.id})
    thread = Repo.insert!(%ProviderEnvironment{account_id: account.id, external_key: "threads/#{Ecto.UUID.generate()}"})
    thread_sandbox = Repo.insert!(%Sandbox{account_id: account.id, state: :running, provider_environment_id: thread.id})
    test_pid = self()

    stub(Sandboxes, :exec, fn _sandbox, _argv, _opts ->
      send(test_pid, :guest_reached)
      {:ok, %{exit_code: 0, stdout: "", stderr: ""}}
    end)

    reject(Commands, :start, 2)
    bearer = oauth(c, "luft:app account:sandboxes:write")

    for sandbox <- [member_sandbox, thread_sandbox] do
      assert request(c, bearer, %{"operation" => "exec", "sandbox_id" => sandbox.id, "argv" => ["env"]}, account.name).status ==
               409

      start = %{
        "operation" => "command_start",
        "sandbox_id" => sandbox.id,
        "command_id" => Ecto.UUID.generate(),
        "command" => "env",
        "stdin" => false,
        "residency" => "work",
        "timeout_ms" => 1000
      }

      assert request(c, bearer, start, account.name).status == 409
      assert request(c, bearer, %{"operation" => "show", "sandbox_id" => sandbox.id}, account.name).status == 409
    end

    refute_received :guest_reached
    workspace = workspace(account)
    Logger.put_module_level(Sandboxes, :info)

    log =
      capture_log([level: :info], fn ->
        assert request(c, bearer, %{"operation" => "exec", "sandbox_id" => workspace.id, "argv" => ["env"]}, account.name).status ==
                 200
      end)

    assert_received :guest_reached
    assert log =~ "sandboxes: luft exec in #{workspace.id} of account #{account.id} by user #{c.user.id}"
  end

  defp workspace(account) do
    binding =
      Repo.insert!(%ProviderEnvironment{account_id: account.id, external_key: "workspaces/#{Ecto.UUID.generate()}"})

    Repo.insert!(%Sandbox{account_id: account.id, state: :running, provider_environment_id: binding.id})
  end

  defp request(c, bearer, body, handle \\ nil) do
    conn = put_req_header(build_conn(), "authorization", "Bearer #{bearer}")
    conn = %{conn | body_params: body}
    WorkspaceCapabilitiesController.call_capability(conn, %{"account_handle" => handle || c.user.account.name})
  end

  defp oauth(c, scope) do
    bearer = TokenGenerator.generate(:access_token, %Token{sub: to_string(c.user.id), client_id: c.client.id})

    Repo.insert!(%Token{
      type: "access_token",
      value: bearer,
      refresh_token: Ecto.UUID.generate(),
      client_id: c.client.id,
      sub: to_string(c.user.id),
      scope: scope
    })

    bearer
  end
end
