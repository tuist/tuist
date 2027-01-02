defmodule TuistWeb.API.CacheControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: false
  use Mimic

  alias Tuist.Accounts
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.API.Pipeline
  alias Tuist.Authorization
  alias Tuist.Billing.UsagePricing
  alias Tuist.CacheActionItems
  alias Tuist.Kura.Demand
  alias Tuist.Kura.Workers.ProvisionOnDemandWorker
  alias Tuist.Projects.Workers.CleanProjectWorker
  alias Tuist.Repo
  alias Tuist.Storage
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.BillingFixtures
  alias TuistTestSupport.Fixtures.KuraFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistWeb.Authentication
  alias TuistWeb.Headers

  setup do
    cache = String.to_atom(UUIDv7.generate())
    {:ok, _} = Cachex.start_link(name: cache)
    %{cache: cache}
  end

  test "denies unrelated cache access without a linked handle", %{conn: conn} do
    stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
    user = AccountsFixtures.unlink_user(AccountsFixtures.user_fixture())
    org = AccountsFixtures.organization_fixture()

    response =
      conn
      |> Authentication.put_current_user(user)
      |> Headers.put_cli_version("4.211.0")
      |> get("/api/cache/endpoints?account_handle=#{org.account.name}")
      |> json_response(403)

    assert response["message"] =~ "user:#{user.id}"
  end

  describe "GET /api/cache/endpoint" do
    setup do
      stub(Tuist.Environment, :tuist_hosted?, fn -> false end)

      stub(Tuist.License, :get_license, fn ->
        {:ok, %Tuist.License{id: "test", features: [], expiration_date: Date.add(Date.utc_today(), 365), valid: true}}
      end)

      reject(Demand, :record, 3)
      :ok
    end

    test "returns the first configured URL as the main endpoint without recording demand", %{conn: conn} do
      stub(Tuist.Environment, :cache_endpoints, fn ->
        ["https://z-main.example.com", "https://a-secondary.example.com"]
      end)

      user = AccountsFixtures.user_fixture()
      conn = conn |> Authentication.put_current_user(user) |> get(~p"/api/cache/endpoint")
      assert json_response(conn, :ok) == %{"endpoint" => "https://z-main.example.com"}
      assert get_resp_header(conn, "cache-control") == ["private, max-age=60"]
      refute_enqueued(worker: ProvisionOnDemandWorker)
    end

    test "returns no endpoint when the server has none configured", %{conn: conn} do
      stub(Tuist.Environment, :cache_endpoints, fn -> [] end)
      user = AccountsFixtures.user_fixture()
      conn = conn |> Authentication.put_current_user(user) |> get(~p"/api/cache/endpoint")
      assert json_response(conn, :ok) == %{"endpoint" => nil}
      assert get_resp_header(conn, "cache-control") == ["private, max-age=5"]
      refute_enqueued(worker: ProvisionOnDemandWorker)
    end

    test "requires authentication", %{conn: conn} do
      conn = get(conn, ~p"/api/cache/endpoint")
      assert json_response(conn, :unauthorized)
      refute_enqueued(worker: ProvisionOnDemandWorker)
    end

    test "network trust permits discovery but never invalid credentials or other cache APIs", %{conn: conn} do
      stub(Tuist.Environment, :network_trusted_cache_access_enabled?, fn -> true end)
      stub(Tuist.Environment, :cache_endpoints, fn -> ["https://cache.internal"] end)
      assert conn |> get(~p"/api/cache/endpoint") |> json_response(200) == %{"endpoint" => "https://cache.internal"}

      for header <- ["", "Bearer ", "Bearer rejected", "Bearer padded ", "Basic invalid"] do
        conn |> put_req_header("authorization", header) |> get(~p"/api/cache/endpoint") |> json_response(401)
      end

      conn
      |> Authentication.put_current_user(AccountsFixtures.user_fixture())
      |> put_req_header("authorization", "Bearer rejected")
      |> get(~p"/api/cache/endpoint")
      |> json_response(401)

      %{conn | req_headers: [{"authorization", "Bearer one"}, {"authorization", "Bearer two"}]}
      |> get(~p"/api/cache/endpoint")
      |> json_response(401)

      for path <- ["/api/cache/access", "/api/cache/endpoints"] do
        conn |> get(path) |> json_response(401)
      end

      conn |> post(~p"/api/cache/token", %{}) |> json_response(401)
    end
  end

  describe "GET /api/cache/endpoints" do
    test "returns list of cache endpoints", %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture()

      expected_endpoints = [
        "https://cache-eu-west-test.tuist.dev",
        "https://cache-us-east-test.tuist.dev"
      ]

      stub(Tuist.Environment, :cache_endpoints, fn -> expected_endpoints end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn = get(conn, ~p"/api/cache/endpoints")

      # Then
      response = json_response(conn, 200)
      assert response["endpoints"] == expected_endpoints
    end

    test "retired handles resolve the owning account's endpoint only after authorization", %{conn: conn} do
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Environment, :cache_endpoints, fn -> [] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      {:ok, renamed} = Accounts.update_account(account, %{name: "renamed-#{account.id}"})
      KuraFixtures.active_server_fixture(renamed, url: "https://new-name.kura.tuist.dev")
      authorized = conn |> Authentication.put_current_user(user) |> Headers.put_client_feature_flags(["kura"])
      response = authorized |> get(~p"/api/cache/endpoints?account_handle=#{account.name}") |> json_response(:ok)
      assert response["endpoints"] == ["https://new-name.kura.tuist.dev"]
      stranger = AccountsFixtures.user_fixture()

      response =
        conn
        |> Authentication.put_current_user(stranger)
        |> Headers.put_client_feature_flags(["kura"])
        |> get(~p"/api/cache/endpoints?account_handle=#{account.name}")
        |> json_response(:ok)

      assert response["endpoints"] == []
    end

    test "refuses a user who is not a member of the account, naming the account they are logged in as", %{conn: conn} do
      # Given
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      organization = AccountsFixtures.organization_fixture(name: "acme-#{System.unique_integer([:positive])}")
      KuraFixtures.active_server_fixture(organization.account, url: "https://acme.kura.tuist.dev")
      stranger = AccountsFixtures.user_fixture()
      stranger_account = Accounts.get_account_from_user(stranger)

      # When
      conn =
        conn
        |> Authentication.put_current_user(stranger)
        |> Headers.put_cli_version("4.211.0")
        |> get(~p"/api/cache/endpoints?account_handle=#{organization.account.name}")

      # Then
      assert %{"message" => message} = json_response(conn, :forbidden)
      assert message =~ "You are logged in as '#{stranger_account.name}'"
      assert message =~ "not a member of '#{organization.account.name}'"
    end

    test "refuses a project from another account without naming a user", %{conn: conn} do
      # Given
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      organization = AccountsFixtures.organization_fixture(name: "acme-#{System.unique_integer([:positive])}")
      other_project = ProjectsFixtures.project_fixture()

      # When
      conn =
        conn
        |> Authentication.put_current_project(other_project)
        |> Headers.put_cli_version("x.y.z")
        |> get(~p"/api/cache/endpoints?account_handle=#{organization.account.name}")

      # Then
      assert json_response(conn, :forbidden) == %{
               "message" => "The credentials in use cannot access the remote cache of '#{organization.account.name}'."
             }
    end

    test "keeps answering earlier Kura CLIs with no endpoints for an account the caller is not a member of", %{
      conn: conn
    } do
      # Given
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      organization = AccountsFixtures.organization_fixture(name: "acme-#{System.unique_integer([:positive])}")
      KuraFixtures.active_server_fixture(organization.account, url: "https://acme.kura.tuist.dev")
      stranger = AccountsFixtures.user_fixture()

      # When
      conn =
        conn
        |> Authentication.put_current_user(stranger)
        |> Headers.put_cli_version("4.210.0")
        |> get(~p"/api/cache/endpoints?account_handle=#{organization.account.name}")

      # Then
      assert json_response(conn, :ok) == %{"endpoints" => [], "provisioning" => false}
    end

    test "returns empty list when self-hosted without endpoints configured", %{conn: conn} do
      # Given
      stub(Tuist.Environment, :tuist_hosted?, fn -> false end)
      stub(Tuist.Environment, :cache_endpoints, fn -> [] end)

      stub(Tuist.License, :get_license, fn ->
        {:ok,
         %Tuist.License{
           id: "test",
           features: [],
           expiration_date: Date.add(Date.utc_today(), 365),
           valid: true
         }}
      end)

      user = AccountsFixtures.user_fixture()

      conn = Authentication.put_current_user(conn, user)

      # When
      conn = get(conn, ~p"/api/cache/endpoints")

      # Then
      response = json_response(conn, 200)
      assert response["endpoints"] == []
    end

    test "returns default endpoints when account_handle is provided but account has no custom endpoints",
         %{conn: conn} do
      # Given
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, _} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})

      expected_endpoints = [
        "https://cache-eu-west-test.tuist.dev",
        "https://cache-us-east-test.tuist.dev"
      ]

      stub(Tuist.Environment, :cache_endpoints, fn -> expected_endpoints end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn = get(conn, ~p"/api/cache/endpoints?account_handle=#{account.name}")

      # Then
      response = json_response(conn, 200)
      assert response["endpoints"] == expected_endpoints
    end

    test "returns custom endpoints when account has custom endpoints configured",
         %{conn: conn} do
      # Given
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, account} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})

      {:ok, _endpoint1} =
        Accounts.create_account_cache_endpoint(account, %{
          url: "https://custom-cache-1.example.com"
        })

      {:ok, _endpoint2} =
        Accounts.create_account_cache_endpoint(account, %{
          url: "https://custom-cache-2.example.com"
        })

      default_endpoints = [
        "https://cache-eu-west-test.tuist.dev",
        "https://cache-us-east-test.tuist.dev"
      ]

      stub(Tuist.Environment, :cache_endpoints, fn -> default_endpoints end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn = get(conn, ~p"/api/cache/endpoints?account_handle=#{account.name}")

      # Then
      response = json_response(conn, 200)

      assert Enum.sort(response["endpoints"]) ==
               Enum.sort([
                 "https://custom-cache-1.example.com",
                 "https://custom-cache-2.example.com"
               ])
    end

    test "returns default endpoints instead of another account's custom endpoints", %{conn: conn} do
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)

      attacker = AccountsFixtures.user_fixture()
      victim = AccountsFixtures.user_fixture()
      victim_account = Accounts.get_account_from_user(victim)
      BillingFixtures.subscription_fixture(account_id: victim_account.id, plan: :enterprise)
      {:ok, victim_account} = Accounts.update_account(victim_account, %{custom_cache_endpoints_enabled: true})

      {:ok, _endpoint} =
        Accounts.create_account_cache_endpoint(victim_account, %{
          url: "https://victim-private-cache.example.com"
        })

      default_endpoints = [
        "https://cache-eu-west-test.tuist.dev",
        "https://cache-us-east-test.tuist.dev"
      ]

      stub(Tuist.Environment, :cache_endpoints, fn -> default_endpoints end)

      conn =
        conn
        |> Authentication.put_current_user(attacker)
        |> get(~p"/api/cache/endpoints?account_handle=#{victim_account.name}")

      assert json_response(conn, :ok) == %{"endpoints" => default_endpoints, "provisioning" => false}
    end

    test "returns Kura endpoints to a project-scoped account token", %{conn: conn} do
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)

      organization = AccountsFixtures.organization_fixture(name: "restricted-org")
      account = organization.account
      project = ProjectsFixtures.project_fixture(account: account)

      KuraFixtures.active_server_fixture(account, url: "https://kura-cache.example.com")

      stub(Tuist.Environment, :cache_endpoints, fn -> [] end)

      conn =
        conn
        |> Plug.Conn.assign(:current_subject, %AuthenticatedAccount{
          account: account,
          scopes: ["project:cache:read"],
          all_projects: false,
          project_ids: [project.id]
        })
        |> Headers.put_client_feature_flags(["kura"])
        |> get(~p"/api/cache/endpoints?account_handle=#{account.name}")

      assert json_response(conn, :ok) == %{"endpoints" => ["https://kura-cache.example.com"], "provisioning" => false}

      # A serving instance is a stable answer, so it is cacheable for the usual
      # interval rather than re-resolved constantly.
      assert ["private, max-age=3600"] = get_resp_header(conn, "cache-control")
    end

    test "shortens the cache lifetime while a dedicated instance is being provisioned back", %{conn: conn} do
      # The stand-in answer stops being right the moment the account's own
      # instance starts serving, which takes seconds, so it is held for no longer
      # than that.
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      # Resolution refuses a service region the deployment does not serve;
      # state the deployment this test assumes rather than inheriting the test
      # env's local-controller-only catalog.
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["us-east", "eu-west"] end)
      stub(Tuist.Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> Headers.put_client_feature_flags(["kura"])
        |> get(~p"/api/cache/endpoints?account_handle=#{account.name}")

      assert json_response(conn, :ok) == %{"endpoints" => ["https://default.tuist.dev"], "provisioning" => true}
      assert ["private, max-age=5"] = get_resp_header(conn, "cache-control")
    end

    test "never hands the legacy cache nodes to a client always routed to Kura while its instance is provisioned back",
         %{conn: conn} do
      # Given
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.Environment, :test?, fn -> false end)
      stub(Tuist.Environment, :kura_available_region_ids, fn -> ["us-east", "eu-west"] end)
      stub(Tuist.Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      # When
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> Headers.put_cli_version("4.209.0-canary.23")
        |> get(~p"/api/cache/endpoints?account_handle=#{account.name}")

      # Then
      # The client polls until its instance serves, so an HTTP cache must not
      # answer those polls.
      assert json_response(conn, :ok) == %{"endpoints" => [], "provisioning" => true}
      assert ["private, no-cache, max-age=5"] = get_resp_header(conn, "cache-control")
    end

    test "routes CLIs from the first version without the kura client feature flag to Kura", %{conn: conn} do
      # Given
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      KuraFixtures.active_server_fixture(account, url: "https://kura-cache.example.com")

      # When
      responses =
        for version <- ["4.209.0-canary.22", "4.209.0-canary.23", "4.209.0", "4.210.0", "x.y.z"] do
          conn
          |> Authentication.put_current_user(user)
          |> Headers.put_cli_version(version)
          |> get(~p"/api/cache/endpoints?account_handle=#{account.name}")
          |> json_response(:ok)
          |> Map.fetch!("endpoints")
        end

      # Then
      assert responses == [
               ["https://default.tuist.dev"],
               ["https://kura-cache.example.com"],
               ["https://kura-cache.example.com"],
               ["https://kura-cache.example.com"],
               ["https://kura-cache.example.com"]
             ]
    end

    test "hands earlier clients the stable Kura hostname for accounts moved off the legacy cache nodes", %{conn: conn} do
      # Given
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Environment, :env, fn -> :prod end)
      stub(Tuist.Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      moved_user = AccountsFixtures.user_fixture()
      moved = Accounts.get_account_from_user(moved_user)
      KuraFixtures.active_server_fixture(moved, url: "https://kura-cache.example.com")
      FunWithFlags.enable(:legacy_cache_clients_on_kura, for_actor: moved)
      other_user = AccountsFixtures.user_fixture()
      other = Accounts.get_account_from_user(other_user)

      request = fn user, account, version, feature_flags ->
        conn
        |> Authentication.put_current_user(user)
        |> Headers.put_cli_version(version)
        |> Headers.put_client_feature_flags(feature_flags)
        |> get(~p"/api/cache/endpoints?account_handle=#{account.name}")
      end

      # When
      legacy = request.(moved_user, moved, "4.208.0", [])
      kura_flag = request.(moved_user, moved, "4.208.0", ["kura"])
      current = request.(moved_user, moved, "4.209.0", [])
      unflagged = request.(other_user, other, "4.208.0", [])

      # Then
      stable = "https://#{String.downcase(moved.name)}.cache.tuist.dev"
      assert json_response(legacy, :ok) == %{"endpoints" => [stable], "provisioning" => false}
      assert json_response(kura_flag, :ok)["endpoints"] == [stable]
      assert json_response(current, :ok)["endpoints"] == ["https://kura-cache.example.com"]
      assert json_response(unflagged, :ok)["endpoints"] == ["https://default.tuist.dev"]
    end

    test "keeps routing earlier CLIs by the kura client feature flag", %{conn: conn} do
      # Given
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      KuraFixtures.active_server_fixture(account, url: "https://kura-cache.example.com")

      # When
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> Headers.put_cli_version("4.208.0")
        |> Headers.put_client_feature_flags(["kura"])
        |> get(~p"/api/cache/endpoints?account_handle=#{account.name}")

      # Then
      assert json_response(conn, :ok)["endpoints"] == ["https://kura-cache.example.com"]
    end

    test "routes Gradle plugins from the first version without the kura client feature flag to Kura", %{conn: conn} do
      # Given
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Tuist.Environment, :cache_endpoints, fn -> ["https://default.tuist.dev"] end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      KuraFixtures.active_server_fixture(account, url: "https://kura-cache.example.com")

      # When
      responses =
        for version <- ["0.14.0", "0.15.0", "1.0.0"] do
          conn
          |> Authentication.put_current_user(user)
          |> put_req_header(Headers.gradle_plugin_version_header(), version)
          |> get(~p"/api/cache/endpoints?account_handle=#{account.name}")
          |> json_response(:ok)
          |> Map.fetch!("endpoints")
        end

      # Then
      assert responses == [
               ["https://default.tuist.dev"],
               ["https://kura-cache.example.com"],
               ["https://kura-cache.example.com"]
             ]
    end

    test "returns ready account Kura endpoints when the client requests Kura and the account is opted in", %{
      conn: conn
    } do
      # Given
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, account} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})

      {:ok, _} =
        Accounts.create_account_cache_endpoint(account, %{
          url: "https://custom-cache.example.com"
        })

      KuraFixtures.active_server_fixture(account, url: "https://kura-cache.example.com")

      stub(Tuist.Environment, :cache_endpoints, fn -> ["https://default-cache.example.com"] end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> Headers.put_client_feature_flags(["kura"])

      # When
      conn = get(conn, ~p"/api/cache/endpoints?account_handle=#{account.name}")

      # Then
      response = json_response(conn, 200)
      assert response["endpoints"] == ["https://kura-cache.example.com"]
    end

    test "returns custom endpoints when the client does not request Kura even if the account has Kura endpoints", %{
      conn: conn
    } do
      # Given
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, account} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})

      {:ok, _} =
        Accounts.create_account_cache_endpoint(account, %{
          url: "https://custom-cache.example.com"
        })

      KuraFixtures.active_server_fixture(account, url: "https://kura-cache.example.com")

      stub(Tuist.Environment, :cache_endpoints, fn -> ["https://default-cache.example.com"] end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn = get(conn, ~p"/api/cache/endpoints?account_handle=#{account.name}")

      # Then
      response = json_response(conn, 200)
      assert response["endpoints"] == ["https://custom-cache.example.com"]
    end

    test "returns custom endpoints when the client requests Kura but the account has no Kura endpoints", %{conn: conn} do
      # Given
      # An account that has never routed through Kura keeps the custom-endpoint
      # behaviour. Stubbed rather than arranged, because the demand this very
      # request records is what makes an account lifecycle-managed, and the
      # window before it is flushed is exactly what this branch serves.
      stub(Tuist.Environment, :tuist_hosted?, fn -> true end)
      stub(Demand, :lifecycle_managed?, fn _account -> false end)
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      BillingFixtures.subscription_fixture(account_id: account.id, plan: :enterprise)
      {:ok, account} = Accounts.update_account(account, %{custom_cache_endpoints_enabled: true})

      {:ok, _} =
        Accounts.create_account_cache_endpoint(account, %{
          url: "https://custom-cache.example.com"
        })

      stub(Tuist.Environment, :cache_endpoints, fn -> ["https://default-cache.example.com"] end)

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> Headers.put_client_feature_flags(["kura"])

      # When
      conn = get(conn, ~p"/api/cache/endpoints?account_handle=#{account.name}")

      # Then
      response = json_response(conn, 200)
      assert response["endpoints"] == ["https://custom-cache.example.com"]
    end

    test "returns default endpoints when account_handle does not exist",
         %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture()

      expected_endpoints = [
        "https://cache-eu-west-test.tuist.dev",
        "https://cache-us-east-test.tuist.dev"
      ]

      stub(Tuist.Environment, :cache_endpoints, fn -> expected_endpoints end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn = get(conn, ~p"/api/cache/endpoints?account_handle=nonexistent-account")

      # Then
      response = json_response(conn, 200)
      assert response["endpoints"] == expected_endpoints
    end

    test "returns Kura endpoints when the client requests Kura and the account has Kura endpoints", %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      KuraFixtures.active_server_fixture(account, region: "eu-west", url: "https://kura-cache-1.example.com")
      KuraFixtures.active_server_fixture(account, region: "us-east", url: "https://kura-cache-2.example.com")

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> Headers.put_client_feature_flags(["kura"])

      # When
      conn = get(conn, ~p"/api/cache/endpoints?account_handle=#{account.name}")

      # Then
      response = json_response(conn, 200)

      assert Enum.sort(response["endpoints"]) ==
               Enum.sort(["https://kura-cache-1.example.com", "https://kura-cache-2.example.com"])
    end

    test "returns the tuist account Kura endpoints when the client requests Kura and the account has Kura endpoints", %{
      conn: conn
    } do
      # Given
      user = AccountsFixtures.user_fixture()
      organization = AccountsFixtures.organization_fixture(name: "tuist", creator: user)
      account = organization.account

      {:ok, _} =
        Accounts.create_account_cache_endpoint(account, %{
          url: "https://default-cache.example.com"
        })

      KuraFixtures.active_server_fixture(account, region: "eu-west", url: "https://kura-cache-1.example.com")
      KuraFixtures.active_server_fixture(account, region: "us-east", url: "https://kura-cache-2.example.com")

      conn =
        conn
        |> Authentication.put_current_user(user)
        |> Headers.put_client_feature_flags(["kura"])

      # When
      conn = get(conn, ~p"/api/cache/endpoints?account_handle=tuist")

      # Then
      response = json_response(conn, 200)

      assert Enum.sort(response["endpoints"]) ==
               Enum.sort(["https://kura-cache-1.example.com", "https://kura-cache-2.example.com"])
    end

    test "returns default endpoints when the account has no ready Kura endpoints", %{
      conn: conn
    } do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      default_endpoints = [
        "https://cache-eu-west-test.tuist.dev",
        "https://cache-us-east-test.tuist.dev"
      ]

      stub(Tuist.Environment, :cache_endpoints, fn -> default_endpoints end)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn = get(conn, ~p"/api/cache/endpoints?account_handle=#{account.name}")

      # Then
      response = json_response(conn, 200)
      assert response["endpoints"] == default_endpoints
    end
  end

  describe "POST /api/cache/token" do
    test "requires authentication", %{conn: conn} do
      # When
      conn = post(conn, ~p"/api/cache/token")

      # Then
      assert json_response(conn, 401) == %{
               "message" => "You need to be authenticated to access this resource."
             }
    end

    # This is the case the endpoint exists for: CI authenticates with an opaque
    # project token, which a cache node cannot verify on its own.
    test "returns a token carrying the project's cache grants", %{conn: conn} do
      # Given
      organization = AccountsFixtures.organization_fixture()
      project = ProjectsFixtures.project_fixture(account: organization.account, preload: [:account])
      conn = Plug.Conn.assign(conn, :current_subject, project)

      stub(TuistWeb.RemoteIp, :origin, fn _ -> "SG" end)

      # When
      conn = post(conn, ~p"/api/cache/token")

      # Then
      assert %{"token" => token, "expires_in" => expires_in} = json_response(conn, 200)
      assert expires_in == Tuist.Cache.cache_token_ttl_seconds()

      handle = "#{project.account.name}/#{project.name}"
      {:ok, claims} = Tuist.CacheGuardian.decode_and_verify(token)
      assert claims["cache_origin"] == "SG"
      assert claims["cache_grants"]["project"]["read"] == [handle]
      assert claims["cache_grants"]["project"]["write"] == [handle]
    end

    test "a non-refreshable account token's cache token never outlives it" do
      # Given
      user = AccountsFixtures.user_fixture(preload: [:account])
      organization = AccountsFixtures.organization_fixture(creator: user, preload: [:account])
      account = organization.account
      ci = %{"type" => "account", "scopes" => ["ci"], "all_projects" => true}

      mint = fn resource, claims, ttl_seconds ->
        {:ok, credential, _claims} = Tuist.Guardian.encode_and_sign(resource, claims, ttl: {ttl_seconds, :second})

        build_conn()
        |> put_req_header("authorization", "Bearer " <> credential)
        |> post(~p"/api/cache/token")
        |> json_response(200)
      end

      # When: an exchanged token with five minutes left, such as a repository
      # Mac's boot credential.
      %{"token" => token, "expires_in" => expires_in} = mint.(account, ci, 300)

      # Then
      assert expires_in in 299..300
      {:ok, claims} = Tuist.CacheGuardian.decode_and_verify(token)
      assert (claims["exp"] - System.system_time(:second)) in 298..300
      assert claims["cache_grants"]["account"]["write"] == [account.name]

      # Near its end it still lasts past the 60 seconds before expiry at which
      # clients exchange again, so it is never stale on arrival.
      assert %{"expires_in" => 120} = mint.(account, ci, 30)

      # One that outlives the cache token's lifetime gets all of it.
      assert %{"expires_in" => 1800} = mint.(account, ci, 3600)

      # A user's session refreshes every few minutes and keeps the full lifetime.
      assert %{"expires_in" => 1800} = mint.(user, %{}, 300)
      assert %{"expires_in" => 1800} = mint.(account, Map.put(ci, "user_id", user.id), 300)
    end

    test "narrows the grants to the full handle it is given", %{conn: conn} do
      # Given
      organization = AccountsFixtures.organization_fixture(preload: [:account])
      target = ProjectsFixtures.project_fixture(account: organization.account, preload: [:account])
      _other = ProjectsFixtures.project_fixture(account: organization.account)

      conn =
        Plug.Conn.assign(conn, :current_subject, %AuthenticatedAccount{
          account: organization.account,
          scopes: ["project:cache:read", "project:cache:write"],
          all_projects: true
        })

      handle = "#{target.account.name}/#{target.name}"

      # When
      conn = post(conn, ~p"/api/cache/token?full_handle=#{handle}")

      # Then
      assert %{"token" => token, "writable" => true} = json_response(conn, 200)
      {:ok, claims} = Tuist.CacheGuardian.decode_and_verify(token)
      assert claims["cache_grants"]["project"]["read"] == [handle]
      assert claims["cache_grants"]["project"]["write"] == [handle]
    end

    test "tells a read-only credential that it cannot write to the project", %{conn: conn} do
      # Given
      organization = AccountsFixtures.organization_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account: organization.account, preload: [:account])

      conn =
        Plug.Conn.assign(conn, :current_subject, %AuthenticatedAccount{
          account: organization.account,
          scopes: ["account:cache:read", "project:cache:read"],
          all_projects: true
        })

      handle = "#{project.account.name}/#{project.name}"

      # When
      conn = post(conn, ~p"/api/cache/token?full_handle=#{handle}")

      # Then
      assert %{"token" => token, "writable" => false} = json_response(conn, 200)
      {:ok, claims} = Tuist.CacheGuardian.decode_and_verify(token)
      assert claims["cache_grants"]["project"]["read"] == [handle]
      assert claims["cache_grants"]["project"]["write"] == []
    end

    test "names the missing scopes when an account token has no project cache access", %{conn: conn} do
      # Given
      organization = AccountsFixtures.organization_fixture(preload: [:account])
      project = ProjectsFixtures.project_fixture(account: organization.account, preload: [:account])

      conn =
        Plug.Conn.assign(conn, :current_subject, %AuthenticatedAccount{
          account: organization.account,
          scopes: ["account:cache:read", "account:cache:write"],
          all_projects: true
        })

      # When
      conn = post(conn, ~p"/api/cache/token?full_handle=#{"#{project.account.name}/#{project.name}"}")

      # Then
      message = json_response(conn, 403)["message"]
      assert message =~ "project:cache:read"
      assert message =~ "project:cache:write"
    end

    test "names the project when an account token with cache scopes is restricted to another one", %{conn: conn} do
      # Given
      organization = AccountsFixtures.organization_fixture(preload: [:account])
      allowed = ProjectsFixtures.project_fixture(account: organization.account, preload: [:account])
      other = ProjectsFixtures.project_fixture(account: organization.account, preload: [:account])

      conn =
        Plug.Conn.assign(conn, :current_subject, %AuthenticatedAccount{
          account: organization.account,
          scopes: ["ci"],
          all_projects: false,
          project_ids: [allowed.id]
        })

      handle = "#{other.account.name}/#{other.name}"

      # When
      conn = post(conn, ~p"/api/cache/token?full_handle=#{handle}")

      # Then
      message = json_response(conn, 403)["message"]
      assert message =~ handle
      refute message =~ "scope"
    end

    test "omits writability from a token that is not scoped to one project", %{conn: conn} do
      # Given
      organization = AccountsFixtures.organization_fixture()
      project = ProjectsFixtures.project_fixture(account: organization.account, preload: [:account])
      conn = Plug.Conn.assign(conn, :current_subject, project)

      # When
      response = conn |> post(~p"/api/cache/token") |> json_response(200)

      # Then
      refute Map.has_key?(response, "writable")
    end
  end

  describe "POST /api/cache/token free tier" do
    test "returns payment required when the scoped account is over the free tier", %{conn: conn} do
      # Given
      threshold = UsagePricing.included_requests()

      user =
        AccountsFixtures.user_fixture(
          current_month_cache_requests: threshold,
          preload: [:account]
        )

      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      conn = Authentication.put_current_user(conn, user)

      # When
      conn = post(conn, ~p"/api/cache/token?#{[full_handle: "#{user.account.name}/#{project.name}"]}")

      # Then
      assert json_response(conn, 402)["message"] =~ "Tuist Air"
    end

    test "says a payment failed when an unpaid subscription left the account over the free tier", %{conn: conn} do
      # Given
      threshold = UsagePricing.included_requests()

      user =
        AccountsFixtures.user_fixture(
          current_month_cache_requests: threshold,
          preload: [:account]
        )

      BillingFixtures.subscription_fixture(account_id: user.account.id, plan: :pro, status: "unpaid")
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      conn = Authentication.put_current_user(conn, user)

      # When
      conn = post(conn, ~p"/api/cache/token?#{[full_handle: "#{user.account.name}/#{project.name}"]}")

      # Then
      assert json_response(conn, 402)["message"] ==
               "A payment for the subscription of the account '#{user.account.name}' failed, so the account is limited to the free tier of the 'Tuist Air' plan, which it has used up. Update the payment method and pay the open invoice at #{url(~p"/#{user.account.name}/billing")} to restore access."
    end

    test "still mints a token while the pro subscription's renewal payment is being retried", %{conn: conn} do
      # Given
      threshold = UsagePricing.included_requests()

      user =
        AccountsFixtures.user_fixture(
          current_month_cache_requests: threshold * 10,
          preload: [:account]
        )

      BillingFixtures.subscription_fixture(account_id: user.account.id, plan: :pro, status: "past_due")
      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      conn = Authentication.put_current_user(conn, user)

      # When
      conn = post(conn, ~p"/api/cache/token?#{[full_handle: "#{user.account.name}/#{project.name}"]}")

      # Then
      assert json_response(conn, 200)["token"]
    end

    # `full_handle` is caller-controlled, so answering 402 for an account the
    # subject cannot reach would turn this into a probe for which accounts are
    # over the free tier.
    test "does not reveal the billing status of an account the subject cannot reach", %{conn: conn} do
      # Given
      threshold = UsagePricing.included_requests()

      blocked =
        AccountsFixtures.user_fixture(
          current_month_cache_requests: threshold,
          preload: [:account]
        )

      project = ProjectsFixtures.project_fixture(account_id: blocked.account.id)
      outsider = AccountsFixtures.user_fixture(preload: [:account])
      conn = Authentication.put_current_user(conn, outsider)

      refusal = fn full_handle ->
        message = conn |> post(~p"/api/cache/token?#{[full_handle: full_handle]}") |> json_response(403)
        String.replace(message["message"], full_handle, "HANDLE")
      end

      # Then
      assert refusal.("#{blocked.account.name}/#{project.name}") == refusal.("missing-account/missing-project")
    end

    test "still mints an unscoped token carrying the refusal when every account is over the free tier", %{conn: conn} do
      # Given
      user =
        AccountsFixtures.user_fixture(
          current_month_cache_requests: UsagePricing.included_requests(),
          preload: [:account]
        )

      conn = Authentication.put_current_user(conn, user)

      # When
      conn = post(conn, ~p"/api/cache/token")

      # Then
      {:ok, claims} = Tuist.CacheGuardian.decode_and_verify(json_response(conn, 200)["token"])
      assert claims["cache_payment_required"] == [user.account.name]
    end

    test "still mints a token while the account is under the free tier", %{conn: conn} do
      # Given
      threshold = UsagePricing.included_requests()

      user =
        AccountsFixtures.user_fixture(
          current_month_cache_requests: threshold - 1,
          preload: [:account]
        )

      project = ProjectsFixtures.project_fixture(account_id: user.account.id)
      conn = Authentication.put_current_user(conn, user)

      # When
      conn = post(conn, ~p"/api/cache/token?#{[full_handle: "#{user.account.name}/#{project.name}"]}")

      # Then
      assert json_response(conn, 200)["token"]
    end
  end

  describe "GET /api/cache/access" do
    test "requires authentication", %{conn: conn} do
      # When
      conn = get(conn, ~p"/api/cache/access")

      # Then
      assert json_response(conn, 401) == %{
               "message" => "You need to be authenticated to access this resource."
             }
    end

    test "returns account-scoped and project-scoped cache access for a user", %{conn: conn} do
      # Given
      user = AccountsFixtures.user_fixture(preload: [:account])
      organization = AccountsFixtures.organization_fixture(name: "acme-org", creator: user)
      Accounts.add_user_to_organization(user, organization, role: :admin)
      project = ProjectsFixtures.project_fixture(account: organization.account)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn = get(conn, ~p"/api/cache/access")

      # Then
      assert %{
               "accounts" => accounts,
               "projects" => projects
             } = json_response(conn, 200)

      assert Enum.sort(accounts) == Enum.sort([user.account.name, organization.account.name])
      assert projects == ["#{organization.account.name}/#{project.name}"]
    end

    test "keeps restricted account tokens project-scoped", %{conn: conn} do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "restricted-org")
      project = ProjectsFixtures.project_fixture(account: organization.account)

      conn =
        Plug.Conn.assign(conn, :current_subject, %AuthenticatedAccount{
          account: organization.account,
          scopes: ["project:cache:read"],
          all_projects: false,
          project_ids: [project.id]
        })

      # When
      conn = get(conn, ~p"/api/cache/access")

      # Then
      assert json_response(conn, 200) == %{
               "payment_required" => [],
               "payment_failed" => [],
               "accounts" => [],
               "projects" => ["#{organization.account.name}/#{project.name}"],
               "cache_grants" => %{
                 "account" => %{"read" => [], "write" => [], "clean" => false},
                 "project" => %{
                   "read" => ["#{organization.account.name}/#{project.name}"],
                   "write" => [],
                   "clean" => false
                 }
               }
             }
    end

    # Cache nodes authorize opaque credentials from this response alone, so it
    # has to say which action each project allows. A credential that reaches a
    # project is not necessarily allowed to write to it, or to use its cache
    # at all.
    test "grants each opaque credential only the cache actions the policy permits", %{conn: conn} do
      # Given
      admin = AccountsFixtures.user_fixture(preload: [:account])
      organization = AccountsFixtures.organization_fixture(name: "grants-org", creator: admin)
      project = ProjectsFixtures.project_fixture(account: organization.account)
      handle = "#{organization.account.name}/#{project.name}"

      tokens_only_organization = AccountsFixtures.organization_fixture(name: "grants-tokens-only-org", creator: admin)

      {:ok, tokens_only_account} =
        Accounts.update_account(tokens_only_organization.account, %{cache_write_policy: :tokens_only})

      tokens_only_project = ProjectsFixtures.project_fixture(account: tokens_only_account)
      tokens_only_handle = "#{tokens_only_account.name}/#{tokens_only_project.name}"

      viewer = AccountsFixtures.user_fixture(preload: [:account])
      :ok = Accounts.add_user_to_organization(viewer, organization, role: :viewer)

      member = AccountsFixtures.user_fixture(preload: [:account])
      :ok = Accounts.add_user_to_organization(member, tokens_only_organization, role: :user)

      account_token = fn scopes ->
        {:ok, {_token, value}} =
          Accounts.create_account_token(%{
            account: organization.account,
            name: "token-#{System.unique_integer([:positive])}",
            scopes: scopes,
            all_projects: true
          })

        value
      end

      # {credential, project, may read, may write}
      cases = [
        {account_token.(["project:cache:read"]), project, handle, true, false},
        {account_token.(["project:previews:read"]), project, handle, false, false},
        {AccountsFixtures.user_access_token(viewer), project, handle, true, false},
        {AccountsFixtures.user_access_token(member), tokens_only_project, tokens_only_handle, true, false},
        # Controls: the same reach with write access keeps it.
        {account_token.(["project:cache:write"]), project, handle, true, true},
        {AccountsFixtures.user_access_token(admin), project, handle, true, true}
      ]

      for {credential, project, handle, may_read, may_write} <- cases do
        # When
        conn =
          conn
          |> put_req_header("authorization", "Bearer #{credential}")
          |> get(~p"/api/cache/access")

        response = json_response(conn, 200)

        # Then
        subject = Authentication.authenticated_subject(conn)
        assert Authorization.authorize(:project_cache_create, subject, project) == :ok == may_write

        assert %{"cache_grants" => %{"project" => %{"read" => reads, "write" => writes}}} = response,
               "no cache grants for #{handle} in #{inspect(response)}"

        assert {handle in response["projects"], handle in reads, handle in writes} ==
                 {may_read, may_read or may_write, may_write},
               "#{handle}: #{inspect(response)}"
      end
    end
  end

  describe "GET /api/cache" do
    test "returns download url", %{conn: conn, cache: cache} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"
      name = "name"
      project_slug = "#{account.name}/#{project.name}"
      cache_category = "builds"
      download_url = "https://tuist.dev/download/1234"
      object_key = "#{project_slug}/#{cache_category}/#{hash}/#{name}"
      date = ~N[2024-04-30 10:20:30Z]

      stub(Tuist.Environment, :test?, fn -> false end)
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.License, :sign, fn ^hash -> "signature" end)
      stub(NaiveDateTime, :utc_now, fn :second -> date end)

      expect(Storage, :generate_download_url, fn ^object_key, _, _ ->
        download_url
      end)

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> get(~p"/api/cache",
          hash: hash,
          name: name,
          project_id: project_slug,
          cache_category: cache_category
        )

      # Then
      response = json_response(conn, 200)
      assert Plug.Conn.get_resp_header(conn, "x-tuist-signature") == ["signature"]
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["url"] == download_url
      assert response_data["expires_at"]
    end

    test "errors if the account has no subscription and they've surpassed their limit", %{
      conn: conn,
      cache: cache
    } do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)

      Repo.update!(
        Ecto.Changeset.change(account,
          current_month_cache_requests: UsagePricing.included_requests() * 2
        )
      )

      hash = "hash"
      name = "name"
      project_slug = "#{account.name}/#{project.name}"
      cache_category = "builds"

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> get(~p"/api/cache",
          hash: hash,
          name: name,
          project_id: project_slug,
          cache_category: cache_category
        )

      # Then
      response = json_response(conn, 402)

      assert response["message"] == ~s"""
             The account '#{account.name}' has reached the limits of the plan 'Tuist Air' and requires upgrading to the plan 'Tuist Pro'. You can upgrade your plan at #{url(~p"/#{account.name}/billing/upgrade")}.
             """
    end

    test "returns download url with downcased full handle", %{conn: conn, cache: cache} do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "MyAccount", preload: [:account])

      project =
        ProjectsFixtures.project_fixture(
          name: "MyProject",
          account_id: organization.account.id
        )

      hash = "hash"
      name = "name"
      full_handle = "MyAccount/MyProject"
      cache_category = "builds"
      download_url = "https://tuist.dev/download/1234"
      object_key = "myaccount/myproject/#{cache_category}/#{hash}/#{name}"
      date = ~N[2024-04-30 10:20:30Z]

      stub(NaiveDateTime, :utc_now, fn :second -> date end)

      expect(Storage, :generate_download_url, fn ^object_key, _, _ ->
        download_url
      end)

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> get(~p"/api/cache",
          hash: hash,
          name: name,
          project_id: full_handle,
          cache_category: cache_category
        )

      # Then
      response = json_response(conn, 200)
      assert response["data"]["url"] == download_url
    end

    test "returns a signed url without consulting storage, so an unstored hash is still a 200", %{
      conn: conn,
      cache: cache
    } do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash-that-was-never-uploaded"
      name = "name"
      project_slug = "#{account.name}/#{project.name}"
      cache_category = "builds"
      download_url = "https://tuist.dev/download/1234"
      object_key = "#{project_slug}/#{cache_category}/#{hash}/#{name}"

      reject(&Storage.object_exists?/2)

      expect(Storage, :generate_download_url, fn ^object_key, _, _ ->
        download_url
      end)

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> get(~p"/api/cache",
          hash: hash,
          name: name,
          project_id: project_slug,
          cache_category: cache_category
        )

      # Then
      response = json_response(conn, 200)
      assert response["data"]["url"] == download_url
    end
  end

  describe "GET /api/cache/exists" do
    test "returns ok when the artifact is stored", %{conn: conn, cache: cache} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"
      name = "name"
      project_slug = "#{account.name}/#{project.name}"
      cache_category = "builds"
      object_key = "#{project_slug}/#{cache_category}/#{hash}/#{name}"

      expect(Storage, :object_exists?, fn ^object_key, _ -> true end)

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> get(~p"/api/cache/exists",
          hash: hash,
          name: name,
          project_id: project_slug,
          cache_category: cache_category
        )

      # Then
      response = json_response(conn, 200)
      assert response["status"] == "success"
    end

    test "returns not found when the artifact is absent", %{conn: conn, cache: cache} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"
      name = "name"
      project_slug = "#{account.name}/#{project.name}"
      cache_category = "builds"
      object_key = "#{project_slug}/#{cache_category}/#{hash}/#{name}"

      expect(Storage, :object_exists?, fn ^object_key, _ -> false end)

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> get(~p"/api/cache/exists",
          hash: hash,
          name: name,
          project_id: project_slug,
          cache_category: cache_category
        )

      # Then
      response = json_response(conn, 404)
      assert [%{"code" => "not_found", "message" => "The artifact was not found"}] = response["errors"]
    end
  end

  describe "legacy cache object keys" do
    # `hash` and `name` become key segments under the caller's project prefix,
    # so a `/` or a dot segment would address another project's or bucket's keys.
    for {field, value} <- [
          {"hash", "../../../victim/app/builds/victimhash"},
          {"hash", ".."},
          {"hash", "."},
          {"name", "../../other/Victim.zip"},
          {"name", "nested/name"},
          {"name", "back\\slash"},
          {"name", "nul\0byte"},
          {"name", "trailing\n"},
          {"name", ""}
        ] do
      test "rejects #{field} #{inspect(value)} before reaching storage", %{conn: conn, cache: cache} do
        project = ProjectsFixtures.project_fixture()
        {:ok, account} = Accounts.get_account_by_id(project.account_id)

        params =
          Map.put(
            %{
              "hash" => "hash",
              "name" => "name",
              "project_id" => "#{account.name}/#{project.name}",
              "cache_category" => "builds"
            },
            unquote(field),
            unquote(value)
          )

        query = fn extra -> params |> Map.merge(extra) |> URI.encode_query() end

        reject(&Storage.object_exists?/2)
        reject(&Storage.generate_download_url/3)
        reject(&Storage.multipart_start/2)
        reject(&Storage.multipart_generate_url/5)
        reject(&Storage.multipart_complete_upload/4)

        conn = conn |> Authentication.put_current_project(project) |> assign(:cache, cache)

        for request <- [
              &get(&1, "/api/cache?#{query.(%{})}"),
              &get(&1, "/api/cache/exists?#{query.(%{})}"),
              &post(&1, "/api/cache/multipart/start?#{query.(%{})}"),
              &post(&1, "/api/cache/multipart/generate-url?#{query.(%{"upload_id" => "1234", "part_number" => "1"})}"),
              &(&1
                |> put_req_header("content-type", "application/json")
                |> post("/api/cache/multipart/complete?#{query.(%{"upload_id" => "1234"})}",
                  parts: [%{part_number: 1, etag: "etag"}]
                ))
            ] do
          response = request.(conn)
          assert json_response(response, 400) == %{"message" => "The request has missing or invalid parameters"}
          assert get_resp_header(response, "x-tuist-signature") == ["tuist"]
        end
      end
    end

    test "accepts dots inside a segment", %{conn: conn, cache: cache} do
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      project_slug = "#{account.name}/#{project.name}"
      object_key = "#{project_slug}/builds/a..b/Framework.xcframework.zip"

      expect(Storage, :object_exists?, fn ^object_key, _ -> true end)

      conn =
        conn
        |> Authentication.put_current_project(project)
        |> assign(:cache, cache)
        |> get(~p"/api/cache/exists",
          hash: "a..b",
          name: "Framework.xcframework.zip",
          project_id: project_slug,
          cache_category: "builds"
        )

      assert json_response(conn, 200)["status"] == "success"
    end
  end

  describe "GET /api/projects/:account_handle/:project_handle/cache/ac/:hash" do
    test "returns cache action item", %{conn: conn, cache: cache} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"

      stub(Tuist.Environment, :test?, fn -> false end)
      stub(Tuist.Environment, :dev?, fn -> false end)
      stub(Tuist.License, :sign, fn ^hash -> "signature" end)

      CacheActionItems.create_cache_action_item(%{
        hash: hash,
        project: project
      })

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/cache/ac/hash")

      # Then
      response = json_response(conn, :ok)

      assert Plug.Conn.get_resp_header(conn, "x-tuist-signature") == ["signature"]
      refute conn.assigns[:cache_outcome]

      assert response == %{
               "hash" => "hash"
             }
    end

    test "returns not found error when the cache action item does not exist", %{
      conn: conn,
      cache: cache
    } do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/cache/ac/hash")

      # Then
      response = json_response(conn, :not_found)

      assert response == %{"message" => "The item doesn't exist in the cache."}
      assert conn.assigns.cache_outcome == :miss
    end

    test "returns a payment required status code if the account has no subscription and their usage is above the threshold",
         %{conn: conn, cache: cache} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"

      Repo.update!(
        Ecto.Changeset.change(account,
          current_month_cache_requests: UsagePricing.included_requests() * 2
        )
      )

      CacheActionItems.create_cache_action_item(%{
        hash: hash,
        project: project
      })

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> get(~p"/api/projects/#{account.name}/#{project.name}/cache/ac/hash")

      # Then
      response = json_response(conn, :payment_required)

      assert response == %{
               "message" => ~s"""
               The account '#{account.name}' has reached the limits of the plan 'Tuist Air' and requires upgrading to the plan 'Tuist Pro'. You can upgrade your plan at #{url(~p"/#{account.name}/billing/upgrade")}.
               """
             }
    end
  end

  describe "POST /api/projects/:account_handle/:project_handle/cache/:category" do
    test "creates a cache action item", %{conn: conn, cache: cache} do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      project_id = project.id
      date = DateTime.utc_now(:second)
      stub(DateTime, :utc_now, fn :second -> date end)
      hash = UUIDv7.generate()

      conn = Authentication.put_current_user(conn, user)

      expect(Pipeline, :async_push, 1, fn {:create_cache_action_item,
                                           %{
                                             project_id: ^project_id,
                                             hash: ^hash,
                                             inserted_at: ^date,
                                             updated_at: ^date
                                           }} ->
        :ok
      end)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> assign(:cache, cache)
        |> post(
          ~p"/api/projects/#{account.name}/#{project.name}/cache/ac",
          %{
            hash: hash
          }
        )

      # Then
      response = json_response(conn, :created)

      assert response == %{
               "hash" => hash
             }
    end

    test "returns created even if the cache action item already exists", %{
      conn: conn,
      cache: cache
    } do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      project_id = project.id
      date = DateTime.utc_now(:second)
      stub(DateTime, :utc_now, fn :second -> date end)
      hash = "hash"

      conn = Authentication.put_current_user(conn, user)

      CacheActionItems.create_cache_action_item(%{
        hash: hash,
        project: project
      })

      expect(Pipeline, :async_push, 1, fn {:create_cache_action_item,
                                           %{
                                             project_id: ^project_id,
                                             hash: ^hash,
                                             inserted_at: ^date,
                                             updated_at: ^date
                                           }} ->
        :ok
      end)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> assign(:cache, cache)
        |> post(
          ~p"/api/projects/#{account.name}/#{project.name}/cache/ac",
          %{
            hash: hash
          }
        )

      # Then
      response = json_response(conn, :created)

      assert response == %{"hash" => hash}
    end

    test "returns a payment_required method if the account doesn't have a subscription and has gone above the threshold",
         %{conn: conn, cache: cache} do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      Repo.update!(
        Ecto.Changeset.change(account,
          current_month_cache_requests: UsagePricing.included_requests() * 2
        )
      )

      project = ProjectsFixtures.project_fixture(account_id: account.id)
      date = DateTime.utc_now(:second)
      stub(DateTime, :utc_now, fn :second -> date end)
      hash = UUIDv7.generate()

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> assign(:cache, cache)
        |> post(
          ~p"/api/projects/#{account.name}/#{project.name}/cache/ac",
          %{
            hash: hash
          }
        )

      # Then
      response = json_response(conn, :payment_required)

      assert response == %{
               "message" => ~s"""
               The account '#{account.name}' has reached the limits of the plan 'Tuist Air' and requires upgrading to the plan 'Tuist Pro'. You can upgrade your plan at #{url(~p"/#{account.name}/billing/upgrade")}.
               """
             }
    end
  end

  describe "POST /api/cache/multipart/start" do
    test "starts multipart upload", %{conn: conn, cache: cache} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"
      name = "name"
      project_id = "#{account.name}/#{project.name}"
      cache_category = "builds"
      upload_id = "12344"
      object_key = "#{project_id}/#{cache_category}/#{hash}/#{name}"

      expect(Storage, :multipart_start, fn ^object_key, _actor ->
        {:ok, upload_id}
      end)

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> post(
          ~p"/api/cache/multipart/start?hash=#{hash}&name=#{name}&project_id=#{project_id}&cache_category=#{cache_category}"
        )

      # # Then
      response = json_response(conn, 200)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["upload_id"] == upload_id
    end

    test "rejects account tokens without cache write scope", %{conn: conn, cache: cache} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"
      name = "name"
      project_id = "#{account.name}/#{project.name}"
      cache_category = "builds"

      conn =
        Plug.Conn.assign(conn, :current_subject, %AuthenticatedAccount{
          account: account,
          scopes: ["project:cache:read"],
          all_projects: true
        })

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> post(
          ~p"/api/cache/multipart/start?hash=#{hash}&name=#{name}&project_id=#{project_id}&cache_category=#{cache_category}"
        )

      # Then
      response = json_response(conn, :forbidden)
      assert response["message"] == "#{account.name} is not authorized to create cache"
    end

    test "returns a payment_required error if the account has no subscription and they've gone above the threshold",
         %{conn: conn, cache: cache} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"
      name = "name"
      project_id = "#{account.name}/#{project.name}"
      cache_category = "builds"

      Repo.update!(
        Ecto.Changeset.change(account,
          current_month_cache_requests: UsagePricing.included_requests() * 2
        )
      )

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> post(
          ~p"/api/cache/multipart/start?hash=#{hash}&name=#{name}&project_id=#{project_id}&cache_category=#{cache_category}"
        )

      # # Then
      response = json_response(conn, :payment_required)

      assert response["message"] == ~s"""
             The account '#{account.name}' has reached the limits of the plan 'Tuist Air' and requires upgrading to the plan 'Tuist Pro'. You can upgrade your plan at #{url(~p"/#{account.name}/billing/upgrade")}.
             """
    end
  end

  describe "POST /api/cache/multipart/generate-url" do
    test "generates the url", %{conn: conn, cache: cache} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"
      name = "name"
      project_id = "#{account.name}/#{project.name}"
      cache_category = "builds"
      upload_id = "1234"
      part_number = "3"
      upload_url = "https://tuist.dev/upload/1234"
      object_key = "#{project_id}/#{cache_category}/#{hash}/#{name}"

      expect(Storage, :multipart_generate_url, fn ^object_key,
                                                  ^upload_id,
                                                  ^part_number,
                                                  _actor,
                                                  [expires_in: _, content_length: 20] ->
        upload_url
      end)

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> post(
          ~p"/api/cache/multipart/generate-url?hash=#{hash}&content_length=20&name=#{name}&project_id=#{project_id}&cache_category=#{cache_category}&part_number=#{part_number}&upload_id=#{upload_id}"
        )

      # Then
      response = json_response(conn, 200)
      assert response["status"] == "success"
      response_data = response["data"]
      assert response_data["url"] == upload_url
    end

    test "errors with a payment_required if the account has no subscription and they've gone above the threshold",
         %{conn: conn, cache: cache} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"
      name = "name"
      project_id = "#{account.name}/#{project.name}"
      cache_category = "builds"
      upload_id = "1234"
      part_number = "3"

      Repo.update!(
        Ecto.Changeset.change(account,
          current_month_cache_requests: UsagePricing.included_requests() * 2
        )
      )

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> post(
          ~p"/api/cache/multipart/generate-url?hash=#{hash}&content_length=20&name=#{name}&project_id=#{project_id}&cache_category=#{cache_category}&part_number=#{part_number}&upload_id=#{upload_id}"
        )

      # Then
      response = json_response(conn, :payment_required)

      assert response["message"] == ~s"""
             The account '#{account.name}' has reached the limits of the plan 'Tuist Air' and requires upgrading to the plan 'Tuist Pro'. You can upgrade your plan at #{url(~p"/#{account.name}/billing/upgrade")}.
             """
    end
  end

  describe "POST /api/cache/multipart/complete" do
    test "completes a multipart upload", %{conn: conn, cache: cache} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"
      name = "name"
      project_slug = "#{account.name}/#{project.name}"
      cache_category = "builds"
      upload_id = "1234"
      object_key = "#{project_slug}/#{cache_category}/#{hash}/#{name}"
      date = ~N[2024-04-30 10:20:30Z]

      parts = [
        %{part_number: 1, etag: "etag1"},
        %{part_number: 2, etag: "etag2"},
        %{part_number: 3, etag: "etag3"}
      ]

      stub(NaiveDateTime, :utc_now, fn :second -> date end)

      expect(Storage, :multipart_complete_upload, fn ^object_key,
                                                     ^upload_id,
                                                     [{1, "etag1"}, {2, "etag2"}, {3, "etag3"}],
                                                     _actor ->
        :ok
      end)

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> assign(:cache, cache)
        |> post(
          ~p"/api/cache/multipart/complete?hash=#{hash}&name=#{name}&project_id=#{project_slug}&cache_category=#{cache_category}&upload_id=#{upload_id}",
          parts: parts
        )

      # Then
      response = json_response(conn, 200)
      assert response["status"] == "success"
      assert response["data"] == %{}
    end

    test "completes a multipart upload when an item was uploaded before", %{
      conn: conn,
      cache: cache
    } do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"
      name = "name"
      project_id = "#{account.name}/#{project.name}"
      cache_category = "builds"
      upload_id = "1234"

      parts = [
        %{part_number: 1, etag: "etag1"},
        %{part_number: 2, etag: "etag2"},
        %{part_number: 3, etag: "etag3"}
      ]

      stub(Storage, :multipart_complete_upload, fn _object_key, _upload_id, _parts, _actor ->
        :ok
      end)

      stub(Storage, :get_object_size, fn _, _ -> {:ok, 1024} end)
      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> assign(:cache, cache)
        |> post(
          ~p"/api/cache/multipart/complete?hash=#{hash}&name=#{name}&project_id=#{project_id}&cache_category=#{cache_category}&upload_id=#{upload_id}",
          parts: parts
        )

      # Then
      response = json_response(conn, 200)
      assert response["status"] == "success"
      assert response["data"] == %{}
    end

    test "returns a conflict when the multipart upload no longer exists", %{conn: conn, cache: cache} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"
      name = "name"
      project_slug = "#{account.name}/#{project.name}"
      cache_category = "builds"
      upload_id = "1234"

      parts = [
        %{part_number: 1, etag: "etag1"},
        %{part_number: 2, etag: "etag2"}
      ]

      stub(Storage, :multipart_complete_upload, fn _object_key, _upload_id, _parts, _actor ->
        {:error, :multipart_upload_not_found}
      end)

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> assign(:cache, cache)
        |> post(
          ~p"/api/cache/multipart/complete?hash=#{hash}&name=#{name}&project_id=#{project_slug}&cache_category=#{cache_category}&upload_id=#{upload_id}",
          parts: parts
        )

      # Then
      response = json_response(conn, :conflict)

      assert response["message"] == "The multipart upload is no longer active. Start a new upload and retry."
    end

    test "succeeds even when object size cannot be retrieved (eventual consistency)", %{
      conn: conn,
      cache: cache
    } do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"
      name = "name"
      project_slug = "#{account.name}/#{project.name}"
      cache_category = "builds"
      upload_id = "1234"

      parts = [
        %{part_number: 1, etag: "etag1"},
        %{part_number: 2, etag: "etag2"}
      ]

      stub(Storage, :multipart_complete_upload, fn _object_key, _upload_id, _parts, _actor ->
        :ok
      end)

      stub(Storage, :get_object_size, fn _, _ -> {:error, :not_found} end)
      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> assign(:cache, cache)
        |> assign(:skip_retry_sleep, true)
        |> post(
          ~p"/api/cache/multipart/complete?hash=#{hash}&name=#{name}&project_id=#{project_slug}&cache_category=#{cache_category}&upload_id=#{upload_id}",
          parts: parts
        )

      # Then
      response = json_response(conn, 200)
      assert response["status"] == "success"
      assert response["data"] == %{}
    end

    test "errors with a payment_required when the account has no subscription and has gone above the limit",
         %{conn: conn, cache: cache} do
      # Given
      project = ProjectsFixtures.project_fixture()
      {:ok, account} = Accounts.get_account_by_id(project.account_id)
      hash = "hash"
      name = "name"
      project_slug = "#{account.name}/#{project.name}"
      cache_category = "builds"
      upload_id = "1234"

      parts = [
        %{part_number: 1, etag: "etag1"},
        %{part_number: 2, etag: "etag2"},
        %{part_number: 3, etag: "etag3"}
      ]

      Repo.update!(
        Ecto.Changeset.change(account,
          current_month_cache_requests: UsagePricing.included_requests() * 2
        )
      )

      conn = Authentication.put_current_project(conn, project)

      # When
      conn =
        conn
        |> put_req_header("content-type", "application/json")
        |> assign(:cache, cache)
        |> post(
          ~p"/api/cache/multipart/complete?hash=#{hash}&name=#{name}&project_id=#{project_slug}&cache_category=#{cache_category}&upload_id=#{upload_id}",
          parts: parts
        )

      # Then
      response = json_response(conn, :payment_required)

      assert response["message"] == ~s"""
             The account '#{account.name}' has reached the limits of the plan 'Tuist Air' and requires upgrading to the plan 'Tuist Pro'. You can upgrade your plan at #{url(~p"/#{account.name}/billing/upgrade")}.
             """
    end
  end

  describe "PUT /api/projects/:account_handle/:project_handle/cache/clean" do
    test "the given user project is cleaned", %{conn: conn, cache: cache} do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      # When
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> assign(:cache, cache)
        |> put(~p"/api/projects/#{account.name}/#{project.name}/cache/clean")

      # Then
      assert_enqueued(
        worker: CleanProjectWorker,
        args: %{project_id: project.id}
      )

      response = response(conn, :no_content)
      assert response == ""
    end

    test "given organization project is cleaned", %{conn: conn, cache: cache} do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)
      user = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(user, organization)

      # When
      conn =
        conn
        |> Authentication.put_current_user(user)
        |> assign(:cache, cache)
        |> put(~p"/api/projects/#{account.name}/#{project.name}/cache/clean")

      # Then
      assert_enqueued(
        worker: CleanProjectWorker,
        args: %{project_id: project.id}
      )

      response = response(conn, :no_content)
      assert response == ""
    end

    test "forbidden error is returned when user doesn't have permission to clean the project cache",
         %{conn: conn, cache: cache} do
      # Given
      organization = AccountsFixtures.organization_fixture(name: "tuist-org")
      account = Accounts.get_account_from_organization(organization)
      project = ProjectsFixtures.project_fixture(account_id: account.id)

      user = Repo.preload(AccountsFixtures.user_fixture(), :account)

      conn = Authentication.put_current_user(conn, user)

      # When
      conn =
        conn
        |> assign(:cache, cache)
        |> put(~p"/api/projects/#{account.name}/#{project.name}/cache/clean")

      # Then
      response = json_response(conn, :forbidden)

      assert response["message"] =~ "this credential cannot clean '#{account.name}/#{project.name}'"
    end

    # Any workflow run gets a `ci` token, including one for a pull request, so
    # writing the cache must not be enough to delete it.
    test "takes a credential someone allowed to write by name, not one CI is handed", %{conn: conn, cache: cache} do
      stub(Tuist.Time, :utc_now, fn -> ~U[2027-01-04 08:00:00Z] end)
      organization = AccountsFixtures.organization_fixture(preload: [:account])
      account = organization.account
      project = ProjectsFixtures.project_fixture(account_id: account.id, preload: [:account])
      viewer = AccountsFixtures.user_fixture()
      Accounts.add_user_to_organization(viewer, organization, role: :viewer)

      token = %AuthenticatedAccount{
        account: account,
        scopes: ["project:cache:write"],
        all_projects: true,
        token_id: UUIDv7.generate()
      }

      clean = fn subject ->
        conn
        |> assign(:current_subject, subject)
        |> assign(:cache, cache)
        |> put(~p"/api/projects/#{account.name}/#{project.name}/cache/clean")
      end

      for subject <- [
            %{token | scopes: ["ci"]},
            %{token | scopes: ["ci"], token_id: nil},
            # What narrowing an exchanged `ci` token can leave it with.
            %{token | token_id: nil},
            %{token | scopes: ["project:cache:read"]},
            %{token | all_projects: false, project_ids: []}
          ] do
        assert json_response(clean.(subject), :forbidden)["message"] =~
                 "this credential cannot clean '#{account.name}/#{project.name}'"
      end

      assert conn
             |> Authentication.put_current_user(viewer)
             |> assign(:cache, cache)
             |> put(~p"/api/projects/#{account.name}/#{project.name}/cache/clean")
             |> json_response(:forbidden)

      refute_enqueued(worker: CleanProjectWorker)

      assert response(clean.(token), :no_content)
      assert response(clean.(%{token | scopes: ["ci", "project:cache:write"]}), :no_content)

      assert conn
             |> Authentication.put_current_project(project)
             |> assign(:cache, cache)
             |> put(~p"/api/projects/#{account.name}/#{project.name}/cache/clean")
             |> response(:no_content)
    end

    test "still takes a ci token, but no reader, before 4 January 2027", %{conn: conn, cache: cache} do
      stub(Tuist.Time, :utc_now, fn -> ~U[2027-01-04 07:59:59Z] end)
      organization = AccountsFixtures.organization_fixture(preload: [:account])
      account = organization.account
      project = ProjectsFixtures.project_fixture(account_id: account.id, preload: [:account])

      for {scopes, status} <- [{["ci"], 204}, {["project:cache:read"], 403}] do
        assert conn
               |> assign(:current_subject, %AuthenticatedAccount{account: account, scopes: scopes, all_projects: true})
               |> assign(:cache, cache)
               |> put(~p"/api/projects/#{account.name}/#{project.name}/cache/clean")
               |> response(status)
      end
    end

    test "not found error is returned when project doesn't exist",
         %{conn: conn, cache: cache} do
      # Given
      user = AccountsFixtures.user_fixture()
      account = Accounts.get_account_from_user(user)

      conn = Authentication.put_current_user(conn, user)

      # When
      {_, _, payload} =
        assert_error_sent(:not_found, fn ->
          conn
          |> assign(:cache, cache)
          |> put(~p"/api/projects/#{account.name}/non-existing-project/cache/clean")
        end)

      # Then
      assert JSON.decode!(payload) ==
               %{"message" => "The project #{account.name}/non-existing-project was not found."}
    end
  end
end
