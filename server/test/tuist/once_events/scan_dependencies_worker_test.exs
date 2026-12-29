defmodule Tuist.OnceEvents.ScanDependenciesWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query

  alias Tuist.AdvisoryIndex
  alias Tuist.MCP.Events.Subscription
  alias Tuist.MCP.Events.Workers.FanoutWorker
  alias Tuist.OnceEvents
  alias Tuist.OnceEvents.DependencyScan
  alias Tuist.OnceEvents.Workers.ScanDependenciesWorker
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  test "only new project findings enqueue notifications, including across runs" do
    user = AccountsFixtures.user_fixture(preload: [:account])
    project = ProjectsFixtures.project_fixture(account: user.account, build_system: :once)
    token = AccountsFixtures.account_token_fixture(account: user.account, scopes: ["mcp"])

    Repo.insert!(%Subscription{
      id: "sub_#{Ecto.UUID.generate()}",
      account_id: user.account.id,
      project_id: project.id,
      user_id: user.id,
      account_token_id: token.id,
      event_name: "dependency.vulnerability_reported",
      callback_url: "https://example.com/events",
      signing_secret: "whsec_" <> Base.encode64(:crypto.strong_rand_bytes(32)),
      refresh_before: DateTime.add(DateTime.utc_now(:second), 3600)
    })

    jobs = from job in Oban.Job, where: job.worker == ^inspect(FanoutWorker), select: job.args
    stub(Req, :post, fn _, opts -> reply(opts, %{"vulns" => [%{"id" => "EXAMPLE-1"}]}) end)

    for _ <- 1..2 do
      {:ok, run} = OnceEvents.upsert_run(%{project_id: project.id, run_id: UUIDv7.generate()})
      scan = pending_scan(run, "widget")
      assert :ok = ScanDependenciesWorker.perform(%Oban.Job{})
      assert [%{"event_name" => "dependency.vulnerability_reported", "finding_id" => id}] = Repo.all(jobs)
      assert {:ok, ^id} = Ecto.UUID.cast(id)
      make_due(scan)
      assert :ok = ScanDependenciesWorker.perform(%Oban.Job{})
      assert [%{"finding_id" => ^id}] = Repo.all(jobs)
    end

    {:ok, run} = OnceEvents.upsert_run(%{project_id: project.id, run_id: UUIDv7.generate()})
    pending_scan(run, "other-widget")
    assert :ok = ScanDependenciesWorker.perform(%Oban.Job{})
    assert length(Repo.all(jobs)) == 2
  end

  test "persists partial positives and independent outcomes, then refreshes without rebuilding" do
    project = ProjectsFixtures.project_fixture()
    {:ok, run} = OnceEvents.upsert_run(%{project_id: project.id, run_id: UUIDv7.generate()})
    positive = pending_scan(run, "public-widget")
    no_matches = pending_scan(run, "safe-widget")
    invalid = pending_scan(run, "invalid-response")

    advisories = %{
      "vulns" => [
        %{
          "id" => "OSV-EXAMPLE-1",
          "summary" => "Example advisory",
          "affected" => [
            affected("public-widget", "2.0.0"),
            affected("another-package", "900.0.0")
          ]
        }
      ],
      "next_page_token" => "more"
    }

    stub(Req, :post, fn "https://api.osv.dev/v1/query", opts ->
      assert opts[:redirect] == false

      case opts[:json] do
        %{"page_token" => "more", "package" => %{"name" => "public-widget"}} ->
          {:ok, %Req.Response{status: 503}}

        %{"package" => %{"name" => "public-widget", "ecosystem" => "npm"}, "version" => "1.0.0"} ->
          reply(opts, advisories)

        %{"package" => %{"name" => "safe-widget"}} ->
          reply(opts, %{})

        %{"package" => %{"name" => "invalid-response"}} ->
          reply(opts, %{"error" => "bad response"})
      end
    end)

    assert :ok = ScanDependenciesWorker.perform(%Oban.Job{})

    assert %{
             status: "failed",
             advisories: [%{"id" => "OSV-EXAMPLE-1", "fixed_versions" => ["2.0.0"]}],
             database: "https://api.osv.dev/v1/query",
             scanned_at: %DateTime{}
           } = Repo.reload!(positive)

    assert %{status: "succeeded", advisories: []} = Repo.reload!(no_matches)
    assert %{status: "failed", advisories: []} = Repo.reload!(invalid)

    complete = AdvisoryIndex.key("npm", "safe-widget", "1.0.0")
    partial = AdvisoryIndex.key("npm", "public-widget", "1.0.0")
    failed = AdvisoryIndex.key("npm", "invalid-response", "1.0.0")
    assert AdvisoryIndex.fetch([complete, partial, failed]) == %{complete => []}

    make_due(positive)
    stub(Req, :post, fn _, _ -> {:error, %Req.TransportError{reason: :timeout}} end)
    assert :ok = ScanDependenciesWorker.perform(%Oban.Job{})
    assert %{status: "failed", advisories: [%{"id" => "OSV-EXAMPLE-1"}]} = Repo.reload!(positive)

    make_due(positive)
    stub(Req, :post, fn _, opts -> reply(opts, %{}) end)
    assert :ok = ScanDependenciesWorker.perform(%Oban.Job{})
    assert %{status: "succeeded", advisories: []} = Repo.reload!(positive)
  end

  test "a superseded run result never reaches the shared index" do
    project = ProjectsFixtures.project_fixture()
    {:ok, run} = OnceEvents.upsert_run(%{project_id: project.id, run_id: UUIDv7.generate()})
    scan = pending_scan(run, "superseded")

    stub(Req, :post, fn _, opts ->
      Repo.delete!(scan)
      reply(opts, %{})
    end)

    assert :ok = ScanDependenciesWorker.perform(%Oban.Job{})
    assert AdvisoryIndex.fetch([AdvisoryIndex.key("npm", "superseded", "1.0.0")]) == %{}
    refute Repo.reload(scan)
  end

  defp pending_scan(run, name) do
    Repo.insert!(%DependencyScan{
      id: Ecto.UUID.generate(),
      once_run_id: run.id,
      next_scan_at: DateTime.utc_now(:second),
      coordinate: %{"ecosystem" => "npm", "name" => name, "version" => "1.0.0"}
    })
  end

  defp make_due(scan) do
    scan |> Repo.reload!() |> Ecto.Changeset.change(next_scan_at: DateTime.utc_now(:second)) |> Repo.update!()
  end

  defp affected(name, fixed) do
    %{
      "package" => %{"ecosystem" => "npm", "name" => name},
      "ranges" => [%{"type" => "SEMVER", "events" => [%{"fixed" => fixed}]}]
    }
  end

  defp reply(opts, payload) do
    {:cont, {_, response}} = opts[:into].({:data, JSON.encode!(payload)}, {Req.new(), %Req.Response{status: 200}})
    {:ok, response}
  end
end
