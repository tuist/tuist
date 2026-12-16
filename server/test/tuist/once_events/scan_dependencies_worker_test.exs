defmodule Tuist.OnceEvents.ScanDependenciesWorkerTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.OnceEvents
  alias Tuist.OnceEvents.DependencyScan
  alias Tuist.OnceEvents.Workers.ScanDependenciesWorker
  alias Tuist.Repo
  alias TuistTestSupport.Fixtures.ProjectsFixtures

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

    make_due(positive)
    stub(Req, :post, fn _, _ -> {:error, %Req.TransportError{reason: :timeout}} end)
    assert :ok = ScanDependenciesWorker.perform(%Oban.Job{})
    assert %{status: "failed", advisories: [%{"id" => "OSV-EXAMPLE-1"}]} = Repo.reload!(positive)

    make_due(positive)
    stub(Req, :post, fn _, opts -> reply(opts, %{}) end)
    assert :ok = ScanDependenciesWorker.perform(%Oban.Job{})
    assert %{status: "succeeded", advisories: []} = Repo.reload!(positive)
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
