defmodule TuistWeb.ZeroToBazelTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use TuistTestSupport.Cases.LiveCase, async: true
  use Mimic

  import Phoenix.LiveViewTest

  alias Tuist.BazelMigrations
  alias Tuist.BazelMigrations.Executor
  alias Tuist.BazelMigrations.ModelKeys
  alias Tuist.BazelMigrations.Workers.RunMigration
  alias Tuist.GitHub.Client
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.VCSFixtures

  setup do
    stub(BazelMigrations, :enabled?, fn _user -> true end)
    stub(BazelMigrations, :launched?, fn -> true end)
    :ok
  end

  describe "the landing page" do
    test "is a standalone, indexable page with its canonical URL and FAQ markup", %{conn: conn} do
      html = conn |> get(~p"/zero-to-bazel") |> html_response(200)
      document = Floki.parse_document!(html)

      assert [canonical] = Floki.attribute(document, "link[rel=canonical]", "href")
      assert URI.parse(canonical).path == "/zero-to-bazel"
      assert Floki.find(document, "meta[name=robots]") == []
      assert html =~ ~s("@type":"FAQPage")
      # Nothing from the dashboard or marketing site: no scripts or stylesheets.
      assert Floki.attribute(document, "script[src]", "src") == []
      assert Floki.find(document, "link[rel=stylesheet]") == []
    end

    test "doesn't exist for visitors the flag doesn't name", %{conn: conn} do
      stub(BazelMigrations, :enabled?, fn _user -> false end)

      assert_error_sent 404, fn -> get(conn, ~p"/zero-to-bazel") end
      assert_error_sent 404, fn -> live(conn, ~p"/zero-to-bazel/start") end
    end

    test "before launch, tells crawlers to stay away even when it renders", %{conn: conn} do
      stub(BazelMigrations, :launched?, fn -> false end)

      conn = get(conn, ~p"/zero-to-bazel")
      document = conn |> html_response(200) |> Floki.parse_document!()

      assert get_resp_header(conn, "x-robots-tag") == ["noindex, nofollow"]
      assert Floki.attribute(document, "meta[name=robots]", "content") == ["noindex, nofollow"]
      assert Floki.find(document, "link[rel=canonical]") == []
    end
  end

  test "the start page asks a signed-out visitor to sign in with GitHub and come back", %{conn: conn} do
    {:ok, _lv, html} = live(conn, ~p"/zero-to-bazel/start")

    assert ["/users/auth/github?return_to=%2Fzero-to-bazel%2Fstart"] =
             html |> Floki.parse_document!() |> Floki.attribute("#zero-to-bazel-github", "href")
  end

  describe "starting a migration" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture(preload: [:account])
      VCSFixtures.github_app_installation_fixture(account: user)

      stub(Client, :list_installation_repositories, fn _installation, _opts ->
        {:ok,
         %{
           repositories: [
             %{name: "engine", full_name: "other/engine", default_branch: "main"},
             %{name: "Zebra", full_name: "acme/Zebra", default_branch: "main"},
             %{name: "engine", full_name: "acme/engine", default_branch: "main"}
           ],
           meta: %{next_url: nil}
         }}
      end)

      stub(Req, :get, fn "https://api.openai.com/v1/models", _opts -> {:ok, %Req.Response{status: 200}} end)
      {:ok, _} = ModelKeys.put_key(user, "openai", "sk-test-key")
      stub(FunWithFlags, :enabled?, fn :bazel_migrations, [for: _] -> true end)

      %{conn: log_in_user(conn, user), user: user}
    end

    test "repository options include the owner and submitting queues a run with visible progress", %{
      conn: conn,
      user: user
    } do
      {:ok, lv, html} = live(conn, ~p"/zero-to-bazel/start")

      assert html |> Floki.parse_document!() |> Floki.attribute("#zero-to-bazel-repository option", "value") ==
               ["acme/engine", "acme/Zebra", "other/engine"]

      assert has_element?(lv, "#zero-to-bazel-repository option", "acme/engine")

      expect(Executor.Sandbox, :authorize, fn account, requester, "other/engine", :read ->
        assert account.id == user.account.id
        assert requester.id == user.id
        :ok
      end)

      lv
      |> form("#zero-to-bazel-form", %{
        "migration" => %{
          "account" => user.account.name,
          "repository" => "other/engine",
          "base_branch" => "main",
          "project_name" => "engine"
        },
        "consent" => "true"
      })
      |> render_submit()

      assert [migration] = BazelMigrations.list([user.account])
      assert migration.repository == "other/engine"
      assert migration.status == "queued"
      assert_enqueued(worker: RunMigration, args: %{migration_id: migration.id})
      assert_redirect(lv, ~p"/zero-to-bazel/runs/#{migration.id}")

      {:ok, run, _html} = live(conn, ~p"/zero-to-bazel/runs/#{migration.id}")
      assert has_element?(run, "#zero-to-bazel-check-checkout[data-state=pending]", "Waiting")
      BazelMigrations.put_step(migration, "checkout", "running")
      assert has_element?(run, "#zero-to-bazel-check-checkout[data-state=running]", "Running")
    end

    test "a rejected submission clearly says nothing started and preserves the selected repository", %{
      conn: conn,
      user: user
    } do
      {:ok, lv, _html} = live(conn, ~p"/zero-to-bazel/start")

      lv
      |> form("#zero-to-bazel-form", %{
        "migration" => %{
          "account" => user.account.name,
          "repository" => "other/engine",
          "base_branch" => "main",
          "project_name" => "NetNewsWire"
        },
        "consent" => "true"
      })
      |> render_submit()

      assert has_element?(lv, "#zero-to-bazel-start-error[role=alert]", "Migration not started.")
      assert render(lv) =~ "use lowercase letters, numbers and hyphens"
      assert has_element?(lv, "#zero-to-bazel-repository option[value='other/engine'][selected]")
      assert has_element?(lv, "#zero-to-bazel-project[value=NetNewsWire]")
      assert BazelMigrations.list([user.account]) == []
      refute_enqueued(worker: RunMigration)
    end
  end

  describe "connecting OpenRouter" do
    setup %{conn: conn} do
      user = AccountsFixtures.user_fixture()
      %{conn: log_in_user(conn, user), user: user}
    end

    test "only a callback carrying the state Tuist sent stores a key", %{conn: conn, user: user} do
      stub(Req, :post, fn _url, _opts -> {:ok, %Req.Response{status: 200, body: %{"key" => "sk-or-user"}}} end)

      conn = get(conn, ~p"/zero-to-bazel/openrouter/connect")

      forged = get(conn, ~p"/zero-to-bazel/openrouter/callback?#{[code: "c", state: "forged"]}")
      assert redirected_to(forged) == "/zero-to-bazel/start"
      assert ModelKeys.get(user) == nil

      conn = get(conn, ~p"/zero-to-bazel/openrouter/connect")
      state = conn |> redirected_to() |> URI.parse() |> Map.fetch!(:query) |> URI.decode_query() |> Map.fetch!("state")
      conn = get(conn, ~p"/zero-to-bazel/openrouter/callback?#{[code: "c", state: state]}")

      assert redirected_to(conn) == "/zero-to-bazel/start"
      assert %{provider: "openrouter"} = ModelKeys.get(user)
    end

    test "picking a provider without sign-in shows where to create a key, and the key unlocks the start", %{
      conn: conn,
      user: user
    } do
      {:ok, lv, html} = live(conn, ~p"/zero-to-bazel/start")
      assert html =~ "Connect a model first."
      refute has_element?(lv, "#zero-to-bazel-model-key")

      html = lv |> element("#zero-to-bazel-provider-openrouter") |> render_click()
      assert html =~ "Continue with OpenRouter"

      lv |> element("#zero-to-bazel-provider-anthropic") |> render_click()
      assert lv |> element("#zero-to-bazel-key-url") |> render() =~ "https://platform.claude.com/settings/keys"

      lv |> element("#zero-to-bazel-provider-openai") |> render_click()
      assert lv |> element("#zero-to-bazel-key-url") |> render() =~ "https://platform.openai.com/api-keys"
      assert has_element?(lv, "#zero-to-bazel-model-key input[name='model_key[provider]'][value='openai']")

      stub(Req, :get, fn "https://api.openai.com/v1/models", _opts -> {:ok, %Req.Response{status: 401}} end)
      rejected = post(conn, ~p"/zero-to-bazel/model-key", %{"model_key" => %{"provider" => "openai", "key" => "sk-x"}})
      assert redirected_to(rejected) == "/zero-to-bazel/start?provider=openai"
      assert Phoenix.Flash.get(rejected.assigns.flash, :error) =~ "OpenAI didn't accept that API key."

      stub(Req, :get, fn "https://api.openai.com/v1/models", _opts -> {:ok, %Req.Response{status: 200}} end)
      conn = post(conn, ~p"/zero-to-bazel/model-key", %{"model_key" => %{"provider" => "openai", "key" => "sk-user"}})
      assert redirected_to(conn) == "/zero-to-bazel/start"

      {:ok, _lv, html} = live(conn, ~p"/zero-to-bazel/start")
      assert html =~ "Connected to your OpenAI API key."
      refute html =~ "Connect a model first."
      assert ModelKeys.provider(user) == :openai
    end
  end
end
