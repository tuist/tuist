defmodule TuistWeb.Internal.AtlasRunnerImageRolloutsControllerTest do
  use TuistTestSupport.Cases.ConnCase, async: true
  use Mimic

  alias Tuist.AtlasWorkloadIdentity
  alias Tuist.Repo
  alias Tuist.Runners.ImageRollout
  alias Tuist.Runners.ImageRolloutEvent
  alias Tuist.Runners.ImageRolloutLine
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
