defmodule Tuist.ClickHouse.ArrayInParamsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query

  alias Tuist.Builds.Build
  alias Tuist.ClickHouseRepo
  alias Tuist.CommandEvents.Event
  alias TuistTestSupport.Fixtures.CommandEventsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures
  alias TuistTestSupport.Fixtures.RunsFixtures

  test "filters by more integers than ClickHouse accepts as separate HTTP fields" do
    # Given
    project = ProjectsFixtures.project_fixture()
    event = CommandEventsFixtures.command_event_fixture(project_id: project.id)
    project_ids = Enum.to_list(-2_000..-1//1) ++ [project.id]

    # When
    ids = ClickHouseRepo.all(from(e in Event, where: e.project_id in ^project_ids, select: e.id))

    # Then
    assert ids == [event.id]
  end

  test "excludes more UUIDs than ClickHouse accepts as separate HTTP fields" do
    # Given
    project = ProjectsFixtures.project_fixture()
    excluded = CommandEventsFixtures.command_event_fixture(project_id: project.id)
    kept = CommandEventsFixtures.command_event_fixture(project_id: project.id)
    excluded_ids = [excluded.id | Enum.map(1..1_500, fn _ -> UUIDv7.generate() end)]

    # When
    ids =
      ClickHouseRepo.all(from(e in Event, where: e.project_id == ^project.id and e.id not in ^excluded_ids, select: e.id))

    # Then
    assert ids == [kept.id]
  end

  test "filters inside a subquery" do
    # Given
    project = ProjectsFixtures.project_fixture()
    event = CommandEventsFixtures.command_event_fixture(project_id: project.id)
    project_ids = Enum.to_list(-2_000..-1//1) ++ [project.id]
    matching = from(e in Event, where: e.project_id in ^project_ids, select: %{id: e.id})

    # When
    ids = ClickHouseRepo.all(from(m in subquery(matching), select: m.id))

    # Then
    assert ids == [event.id]
  end

  test "preloads an association of more parents than ClickHouse accepts as separate HTTP fields" do
    # Given
    {:ok, build} =
      RunsFixtures.build_fixture(
        machine_metrics: [
          %{
            timestamp: 1_700_000_000.0,
            cpu_usage_percent: 45.5,
            memory_used_bytes: 8_000_000_000,
            memory_total_bytes: 16_000_000_000,
            network_bytes_in: 1_000_000,
            network_bytes_out: 500_000,
            disk_bytes_read: 2_000_000,
            disk_bytes_written: 1_500_000
          }
        ]
      )

    builds = [build | Enum.map(1..1_500, fn _ -> %Build{id: UUIDv7.generate()} end)]

    # When
    [preloaded | others] = ClickHouseRepo.preload(builds, :machine_metrics)

    # Then
    assert [%{cpu_usage_percent: 45.5}] = preloaded.machine_metrics
    assert Enum.all?(others, &(&1.machine_metrics == []))
  end

  test "leaves an empty list matching nothing" do
    # Given
    project = ProjectsFixtures.project_fixture()
    CommandEventsFixtures.command_event_fixture(project_id: project.id)

    # When
    ids = ClickHouseRepo.all(from(e in Event, where: e.project_id in ^[], select: e.id))

    # Then
    assert ids == []
  end

  describe "behind a proxy that limits the request line like Envoy" do
    defmodule ClickHouseProxy do
      @moduledoc false
      @behaviour Plug

      @impl true
      def init(upstream), do: upstream

      @impl true
      def call(conn, upstream) do
        {:ok, body, conn} = Plug.Conn.read_body(conn, length: 64_000_000)
        headers = Enum.reject(conn.req_headers, fn {name, _} -> name in ["host", "content-length"] end)

        response =
          Req.post!("#{upstream}#{conn.request_path}?#{conn.query_string}",
            headers: headers,
            body: body,
            retry: false,
            decode_body: false,
            compressed: false
          )

        response.headers
        |> Enum.reject(fn {name, _} -> name in ["transfer-encoding", "content-length", "connection"] end)
        |> Enum.reduce(conn, fn {name, values}, conn -> Plug.Conn.put_resp_header(conn, name, Enum.join(values, ",")) end)
        |> Plug.Conn.send_resp(response.status, response.body)
      end
    end

    setup do
      config = Application.fetch_env!(:tuist, ClickHouseRepo)

      # Envoy's default `max_request_headers_kb`, which counts the request line.
      proxy =
        start_supervised!(
          {Bandit,
           plug: {ClickHouseProxy, "http://#{config[:hostname]}:#{config[:port]}"},
           ip: :loopback,
           port: 0,
           http_1_options: [max_request_line_length: 60 * 1024]}
        )

      {:ok, {_ip, port}} = ThousandIsland.listener_info(proxy)
      # One FileChanges chunk: 900 paths, about 90 KB.
      paths = for i <- 1..900, do: "app/src/main/kotlin/com/example/feature#{i}/#{String.duplicate("x", 50)}/File#{i}.kt"
      %{port: port, paths: paths}
    end

    test "filters by a list larger than the request line allows", %{port: port, paths: paths} do
      # Given
      repo = start_supervised!({ClickHouseRepo, name: nil, port: port, pool_size: 1})
      ClickHouseRepo.put_dynamic_repo(repo)

      # When
      names = ClickHouseRepo.all(from(e in Event, where: e.name in ^paths, select: e.name))

      # Then
      assert names == []
    end

    test "inserts the result of a select over a list larger than the request line allows", %{port: port, paths: paths} do
      # Given
      repo =
        start_supervised!({Tuist.IngestRepo, name: nil, port: port, pool: DBConnection.ConnectionPool, pool_size: 1})

      Tuist.IngestRepo.put_dynamic_repo(repo)

      # When
      result =
        Tuist.IngestRepo.query!(
          "INSERT INTO FUNCTION null('path String') SELECT arrayJoin({paths:Array(String)})",
          %{"paths" => paths}
        )

      # Then
      assert result.num_rows == 900
    end
  end
end
