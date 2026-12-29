defmodule Tuist.Accounts.UserGitHubConnectionTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.VCSFixtures

  alias Tuist.Accounts
  alias Tuist.Accounts.UserGitHubConnection
  alias Tuist.Accounts.Workers.SecurityNotificationWorker
  alias Tuist.GitHub.Client
  alias Tuist.VCS.RepositoryBroker

  @redirect "luft://oauth-callback"

  defp start(user, verifier) do
    challenge = Base.url_encode64(:crypto.hash(:sha256, verifier), padding: false)

    {:ok, token} =
      UserGitHubConnection.start_attempt(user, %{
        "code_challenge" => challenge,
        "redirect_uri" => @redirect,
        "state" => "s"
      })

    {:ok, attempt} = UserGitHubConnection.verify_attempt(token)
    attempt
  end

  defp code(url), do: url |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("code")

  test "one GitHub account connects to several Tuist users, including one whose sign-in it is" do
    owner = user_fixture()
    oauth2_identity_fixture(user: owner, provider: :github, id_in_provider: "42")
    other = user_fixture()
    verifier = String.duplicate("v", 43)

    for user <- [owner, other] do
      url = user |> start(verifier) |> UserGitHubConnection.issue_code(%{id: "42", login: "ana"})
      assert {:ok, %{github_id: "42"}} = UserGitHubConnection.redeem(user, code(url), verifier)
    end

    assert %{github_id: "42"} = UserGitHubConnection.get(owner)
    assert %{github_id: "42"} = UserGitHubConnection.get(other)
  end

  test "only the user who started the attempt, with its verifier, redeems the code" do
    user = user_fixture()
    attacker = user_fixture()
    verifier = String.duplicate("v", 43)
    url = user |> start(verifier) |> UserGitHubConnection.issue_code(%{id: "42", login: "ana"})
    assert URI.parse(url).query |> URI.decode_query() |> Map.fetch!("state") == "s"

    assert {:error, :invalid_code} = UserGitHubConnection.redeem(attacker, code(url), verifier)
    assert {:error, :invalid_code} = UserGitHubConnection.redeem(user, code(url), String.duplicate("w", 43))
    assert is_nil(UserGitHubConnection.get(user))
    assert {:ok, _} = UserGitHubConnection.redeem(user, code(url), verifier)
  end

  test "an attempt only returns to Luft's native callbacks" do
    user = user_fixture()
    challenge = String.duplicate("c", 43)

    for uri <- ["https://evil.example/callback", "luft://elsewhere", "http://127.0.0.1:80/other"] do
      assert {:error, :invalid_request} =
               UserGitHubConnection.start_attempt(user, %{"code_challenge" => challenge, "redirect_uri" => uri})
    end

    assert {:ok, _} =
             UserGitHubConnection.start_attempt(user, %{
               "code_challenge" => challenge,
               "redirect_uri" => "http://127.0.0.1:53211/callback"
             })
  end

  test "connecting another GitHub account replaces the previous one" do
    user = user_fixture()
    assert {:ok, _} = UserGitHubConnection.connect(user, %{id: "1", login: "a"})
    assert {:ok, _} = UserGitHubConnection.connect(user, %{id: "2", login: "b"})
    assert %{github_id: "2", github_login: "b"} = UserGitHubConnection.get(user)
    assert :ok = UserGitHubConnection.disconnect(user)
    assert is_nil(UserGitHubConnection.get(user))
  end

  test "connecting and disconnecting email the user" do
    user = user_fixture()
    {:ok, _} = UserGitHubConnection.connect(user, %{id: "1", login: "a"})
    assert_enqueued(worker: SecurityNotificationWorker, args: %{user_id: user.id, event: "github_connected"})
    :ok = UserGitHubConnection.disconnect(user)
    assert_enqueued(worker: SecurityNotificationWorker, args: %{user_id: user.id, event: "github_disconnected"})
  end

  test "a first mailbox proof ends a connection made while the password was unproven" do
    user = user_fixture(email: "unproven-#{System.unique_integer([:positive])}@example.com", confirmed_at: nil)
    {:ok, _} = UserGitHubConnection.connect(user, %{id: "1", login: "a"})

    assert {:ok, _} = Accounts.record_mailbox_proof(user)
    assert is_nil(UserGitHubConnection.get(user))
    # The stale user the request authenticated with can no longer connect.
    assert {:error, :credentials_revoked} = UserGitHubConnection.connect(user, %{id: "2", login: "b"})
  end

  test "repository permission uses the connected GitHub account over the sign-in one" do
    user = user_fixture()
    github_app_installation_fixture(account: user)
    oauth2_identity_fixture(user: user, provider: :github, id_in_provider: "1")
    {:ok, _} = UserGitHubConnection.connect(user, %{id: "2", login: "connected"})
    test = self()

    stub(Client, :get_user_by_id, fn %{id: id} ->
      send(test, {:github_id, id})
      {:ok, %Tuist.VCS.User{username: "connected"}}
    end)

    stub(Client, :get_repository_permission, fn _ -> {:ok, "read"} end)

    stub(Client, :list_installation_repositories, fn _, _ ->
      {:ok, %{meta: %{next_url: nil}, repositories: [%{full_name: "Tuist/Example", default_branch: "main"}]}}
    end)

    assert {:ok, _} = RepositoryBroker.authorize(user.account, user, "Tuist/Example", :read)
    assert_received {:github_id, "2"}
  end
end
