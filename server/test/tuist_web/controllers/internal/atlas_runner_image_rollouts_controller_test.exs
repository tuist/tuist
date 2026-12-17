defmodule TuistWeb.Internal.AtlasRunnerImageRolloutsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.AtlasWorkloadIdentity
  alias Tuist.Repo
  alias Tuist.Runners.ImageRollout
  alias Tuist.Runners.ImageRolloutEvent
  alias Tuist.Runners.ImageRolloutLine
  alias Tuist.Runners.ImageStaging
  alias Tuist.Runners.LineImages
  alias TuistWeb.RateLimit

  @path "/api/internal/atlas/runners/image-rollout"
  @digest "ghcr.io/tuist/tuist-linux-runner@sha256:" <> String.duplicate("a", 64)

  setup do
    stub(RateLimit.Atlas, :hit, fn _conn -> {:allow, 1} end)
    stub(AtlasWorkloadIdentity, :verify, fn "valid-token" -> {:ok, %{namespace: "atlas-production", name: "atlas"}} end)
    :ok
  end

  test "rejects unauthenticated callers", %{conn: conn} do
    assert conn |> get(@path) |> json_response(401)
  end

  test "reports not found when the platform has no rollout", %{conn: conn} do
    rollout(:macos, "0.88.2")

    assert %{"error" => "resource_not_found"} =
             conn |> authed() |> get(@path, platform: "linux") |> json_response(404)
  end

  test "rejects an unknown platform", %{conn: conn} do
    assert conn |> authed() |> get(@path, platform: "windows") |> json_response(422)
  end

  test "returns the platform's latest rollout with each line's gate verdict", %{conn: conn} do
    rollout(:macos, "0.88.2")
    older = rollout(:linux, "0.47.0")
    complete(older)
    linux = rollout(:linux, "0.47.1")
    line(linux, "linux.2vcpu-8gb")
    line(linux, "linux.8vcpu-32gb")

    event(linux, "line_promoted", %{
      line: "linux.2vcpu-8gb",
      image: @digest,
      gate: "judged",
      candidate: %{jobs: 40, failures: 1},
      control: %{jobs: 900, failures: 20}
    })

    event(linux, "line_promoted", %{line: "linux.8vcpu-32gb", image: @digest, gate: "soak_only"})
    complete(linux)

    body = conn |> authed() |> get(@path, platform: "linux") |> json_response(200)

    assert %{"release" => "0.47.1", "platform" => "linux", "status" => "completed"} = body["rollout"]
    lines = Map.new(body["lines"], &{&1["line"], &1})

    assert %{"gate" => "judged", "candidate" => %{"jobs" => 40, "failures" => 1}} =
             lines["linux.2vcpu-8gb"]["promotion"]

    assert %{"gate" => "soak_only"} = lines["linux.8vcpu-32gb"]["promotion"]
    assert [%{"action" => "line_promoted"}, %{"action" => "line_promoted"}] = body["events"]
  end

  test "reads a rollout by id regardless of platform", %{conn: conn} do
    macos = rollout(:macos, "0.88.2")
    rollout(:linux, "0.47.1")

    assert %{"rollout" => %{"release" => "0.88.2"}} =
             conn |> authed() |> get(@path, id: macos.id, platform: "linux") |> json_response(200)
  end

  describe "a line's rollback" do
    @actor %{"id" => "6f0c2d1e-0f3a-4f63-9b8e-3f6f8e1d2c4b", "email" => "marek@tuist.dev"}
    @baseline "ghcr.io/tuist/tuist-runner@sha256:" <> String.duplicate("b", 64)
    @current "ghcr.io/tuist/tuist-runner@sha256:" <> String.duplicate("c", 64)

    setup do
      macos = rollout(:macos, "0.91.3")

      %{
        runner_image_rollout_id: macos.id,
        line: "bundle-26.stacked",
        candidate_pool: "pool-bundle-26-candidate",
        baseline_image: @baseline,
        target_image: @current
      }
      |> ImageRolloutLine.create_changeset()
      |> Repo.insert!()

      complete(macos)
      stub(LineImages, :image, fn "bundle-26.stacked" -> {:ok, @current} end)
      stub(LineImages, :upcoming, fn -> {:ok, nil} end)
      stub(LineImages, :sync_upcoming, fn _config_map, _staged, _held -> :ok end)
      stub(LineImages, :promote, fn _line, _image -> :ok end)
      stub(ImageStaging, :holding, fn _image, _current -> {:ok, {3, 20}} end)
      :ok
    end

    test "holds the line while its hosts stage the image, shows it in the rollout, and lifts once", %{conn: conn} do
      rollback = "/api/internal/atlas/runners/image-lines/bundle-26.stacked/rollback"
      body = %{"image" => @baseline, "reason" => "clone failures", "actor" => @actor, "interface" => "mcp"}

      assert %{
               "hold" => %{
                 "status" => "staging",
                 "hosts_holding" => 3,
                 "hosts_serving" => 20,
                 "held_by" => "marek@tuist.dev"
               }
             } =
               conn |> authed() |> post(rollback, body) |> json_response(200)

      assert %{"error" => "already_held"} = conn |> authed() |> post(rollback, body) |> json_response(409)

      assert %{"holds" => [%{"line" => "bundle-26.stacked", "status" => "staging"}]} =
               conn |> authed() |> get(@path) |> json_response(200)

      lift = "/api/internal/atlas/runners/image-lines/bundle-26.stacked/lift"
      lift_body = %{"reason" => "fixed", "actor" => @actor, "interface" => "mcp"}
      assert %{"hold" => %{"status" => "lifted"}} = conn |> authed() |> post(lift, lift_body) |> json_response(200)
      assert %{"error" => "not_held"} = conn |> authed() |> post(lift, lift_body) |> json_response(409)
    end

    test "refuses an image the line never ran", %{conn: conn} do
      body = %{
        "image" => "ghcr.io/tuist/tuist-runner@sha256:" <> String.duplicate("e", 64),
        "reason" => "typo",
        "actor" => @actor,
        "interface" => "mcp"
      }

      assert %{"error" => "not_in_history"} =
               conn
               |> authed()
               |> post("/api/internal/atlas/runners/image-lines/bundle-26.stacked/rollback", body)
               |> json_response(422)
    end
  end

  defp rollout(platform, release) do
    %{release: release, mode: :progressive, platform: platform}
    |> ImageRollout.create_changeset()
    |> Repo.insert!()
  end

  defp complete(rollout) do
    rollout
    |> ImageRollout.update_changeset(%{status: :completed, completed_at: DateTime.utc_now(:second)})
    |> Repo.update!()
  end

  defp line(rollout, name) do
    %{
      runner_image_rollout_id: rollout.id,
      line: name,
      candidate_pool: "pool-#{name}-candidate",
      baseline_image: @digest,
      target_image: @digest
    }
    |> ImageRolloutLine.create_changeset()
    |> Repo.insert!()
  end

  defp event(rollout, action, metadata) do
    %{runner_image_rollout_id: rollout.id, action: action, actor: "system", metadata: metadata}
    |> ImageRolloutEvent.create_changeset()
    |> Repo.insert!()
  end

  defp authed(conn), do: put_req_header(conn, "authorization", "Bearer valid-token")
end
