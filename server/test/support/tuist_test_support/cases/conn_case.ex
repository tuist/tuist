defmodule TuistTestSupport.Cases.ConnCase do
  @moduledoc """
  This module defines the test case to be used by
  tests that require setting up a connection.

  Such tests rely on `Phoenix.ConnTest` and also
  import other functionality to make it easier
  to build common data structures and query the data layer.

  Finally, if the test case interacts with the database,
  we enable the SQL sandbox, so changes done to the database
  are reverted at the end of every test. If you are using
  PostgreSQL, you can even run database tests asynchronously
  by setting `use TuistTestSupport.Cases.ConnCase, async: true`, although
  this option is not recommended for other databases.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      use TuistWeb, :verified_routes
      use Oban.Testing, repo: Tuist.Repo

      import Phoenix.ConnTest, except: [build_conn: 0]
      import Plug.Conn
      import TuistTestSupport.Cases.ConnCase
      import TuistTestSupport.Utilities

      # The default endpoint for testing
      @endpoint TuistWeb.Endpoint
    end
  end

  setup tags do
    TuistTestSupport.Cases.DataCase.setup_sandbox(tags)

    {:ok, conn: build_conn()}
  end

  @doc """
  Builds a connection from an address of the test's own.

  Rate limits count requests per address, and their counters outlive a test. From
  a shared address, the sign-ins of unrelated tests use up one allowance.
  `recycle/1` keeps the address.
  """
  def build_conn do
    <<a, b, c>> = <<:erlang.phash2(self(), 0x1000000)::24>>
    %{Phoenix.ConnTest.build_conn() | remote_ip: {127, a, b, c}}
  end

  @doc """
  Setup helper that registers and logs in users.

      setup :register_and_log_in_user

  It stores an updated connection and a registered user in the
  test context.
  """
  def register_and_log_in_user(%{conn: conn}) do
    user = TuistTestSupport.Fixtures.AccountsFixtures.user_fixture()
    %{conn: log_in_user(conn, user), user: user}
  end

  @doc """
  Logs the given `user` into the `conn`.

  It returns an updated `conn`.
  """
  def log_in_user(conn, user, auth \\ %{}) do
    token = Tuist.Accounts.generate_user_session_token(user, auth)

    # A real sign-in also records its method in the browser session
    # (`TuistWeb.BrowserSession.put_authentication/4`).
    session = if auth[:auth_method], do: %{auth_method: auth[:auth_method]}, else: %{}

    conn
    |> Phoenix.ConnTest.init_test_session(session)
    |> Plug.Conn.put_session(:user_token, token)
  end

  @doc """
  Signs `user` in the way an operator opens `/ops` on Tuist-hosted: through
  Google SSO in the operator domain's Workspace
  (`Tuist.Accounts.operator_session?/1`).
  """
  def log_in_operator(conn, user) do
    log_in_user(conn, user, %{
      auth_method: :google,
      provider_organization_id: Tuist.Environment.operator_email_domain()
    })
  end
end
