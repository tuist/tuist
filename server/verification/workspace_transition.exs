# Private control pipe for workspace_transition.py. Only the driver owns the databases.
defmodule WorkspaceRehearsal do
  @moduledoc false

  import Phoenix.ConnTest

  alias Tuist.Accounts
  alias Tuist.Accounts.AgentAuth
  alias Tuist.Accounts.AgentRegistration
  alias Tuist.Authentication
  alias Tuist.Environment
  alias Tuist.Repo
  alias TuistWeb.BrowserSession
  alias TuistWeb.Endpoint

  @endpoint Endpoint

  def run do
    :test = Mix.env()
    database = System.fetch_env!("TUIST_SERVER_TEST_POSTGRES_DB")
    true = Regex.match?(~r/^tuist_identity_[a-f0-9]{16}$/, database)

    for repo <- [Repo, Tuist.IngestRepo, Tuist.ClickHouseRepo, Tuist.OpsClickHouseRepo] do
      config = Application.fetch_env!(:tuist, repo)
      ^database = config[:database]
      true = config[:hostname] in ["localhost", "127.0.0.1"]
      Application.put_env(:tuist, repo, Keyword.merge(config, pool: DBConnection.ConnectionPool, pool_size: 6))
    end

    if System.get_env("TUIST_PERSONAL_GRANT_READER_FLOOR_CONFIRMED") == "true" do
      false = Code.ensure_loaded?(Tuist.Accounts.WorkspaceTransition)
      %JOSE.JWK{} = Application.fetch_env!(:tuist, :personal_grant_public_key)
      nil = Application.get_env(:tuist, :personal_grant_signing_key)
      false = Application.get_env(:tuist, :membership_signup, false)
      false = Application.get_env(:tuist, :rotate_linked_grants, false)
    end

    # Undo the test suite's opt-in to durable creator writes.
    Application.put_env(:tuist, :identity_readers_ready, false)

    endpoint = Application.fetch_env!(:tuist, Endpoint)
    {127, 0, 0, 1} = endpoint[:http][:ip]
    Bamboo.TestAdapter = Application.fetch_env!(:tuist, Tuist.Mailer)[:adapter]

    Environment.put_application_secrets(
      Map.put(Environment.secrets(), "mailing", %{"from_address" => "noreply@example.invalid"})
    )

    Application.put_env(:tuist, Endpoint, Keyword.put(endpoint, :server, true))
    Logger.configure(level: :error)
    {:ok, _} = Application.ensure_all_started(:tuist)
    {:ok, {{127, 0, 0, 1}, port}} = Endpoint.server_info(:http)
    reply(port)

    for line <- IO.stream(:stdio, :line) do
      line |> JSON.decode!() |> handle() |> reply()
    end
  end

  defp reply(result), do: IO.puts("REHEARSAL " <> JSON.encode!(result))

  defp handle(["seed", handle, password]) do
    {:ok, user} =
      Accounts.create_user(handle <> "@example.com",
        handle: handle,
        password: password,
        confirmed_at: DateTime.utc_now(:second),
        email_verified_at: DateTime.utc_now(:second),
        setup_billing: false
      )

    token = Accounts.generate_user_session_token(user)
    conn = init_test_session(build_conn(), %{})

    conn =
      BrowserSession.put_authentication(%{conn | secret_key_base: Endpoint.config(:secret_key_base)}, token, :password)

    [{key, %{value: value}}] = Map.to_list(conn.resp_cookies)
    %{id: user.id, cookie: key <> "=" <> value, account: get_in(user, [Access.key(:account), Access.key(:id)])}
  end

  defp handle(["approve", id, code]) do
    {:ok, _} = Accounts.approve_device_code_by_user_code(code, Accounts.get_user_by_id(id))
    :ok
  end

  defp handle(["consent", id, challenge]) do
    token = Accounts.generate_user_session_token(Accounts.get_user_by_id(id))

    params = %{
      response_type: "code",
      client_id: Environment.luft_server_oauth_client_id(),
      redirect_uri: hd(Environment.luft_server_oauth_redirect_uris()),
      scope: "openid profile email",
      state: "rehearsal",
      nonce: "rehearsal",
      code_challenge: challenge,
      code_challenge_method: "S256"
    }

    path = "/oauth2/authorize?" <> URI.encode_query(params)
    page = build_conn() |> init_test_session(%{user_token: token}) |> get(path)
    200 = page.status

    page
    |> recycle()
    |> post(path, %{"consent" => "allow"})
    |> redirected_to()
    |> URI.parse()
    |> Map.fetch!(:query)
    |> URI.decode_query()
    |> Map.fetch!("code")
  end

  defp handle(["revoke", refresh]) do
    {:ok, _} = Authentication.revoke(refresh)
    :ok
  end

  defp handle(["queue"]) do
    {:ok, %{registration: registration}} =
      AgentAuth.create_protocol_registration(%{registration_type: :service_auth, login_hint: "pending@example.com"})

    Repo.update!(Ecto.Changeset.change(registration, claim_token_expires_at: DateTime.add(DateTime.utc_now(:second), -1)))
    registration.id
  end

  defp handle(["drain", id]) do
    %{status: :pending} = Repo.get!(AgentRegistration, id)
    %{failure: 0} = Oban.drain_queue(queue: :default, with_scheduled: true)
    %{status: :expired} = Repo.get!(AgentRegistration, id)
    :ok
  end
end

WorkspaceRehearsal.run()
