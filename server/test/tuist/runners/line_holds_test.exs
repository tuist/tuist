defmodule Tuist.Runners.LineHoldsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query

  alias Tuist.Repo
  alias Tuist.Runners.ImageLineHold
  alias Tuist.Runners.ImageRolloutLine
  alias Tuist.Runners.ImageRollouts
  alias Tuist.Runners.ImageStaging
  alias Tuist.Runners.LineHolds
  alias Tuist.Runners.LineImages

  @line "bundle-26.stacked"
  @pool "tuist-ber1-bundle-26-candidate"

  defp image(char), do: "ghcr.io/tuist/tuist-runner@sha256:" <> String.duplicate(char, 64)

  # bundle-26 ran a, then b, then c, and runs d now: 0.90.0 went to b,
  # 0.91.1 to c and 0.91.3 to d.
  setup do
    test_pid = self()
    history = [{"0.90.0", "a", "b"}, {"0.91.1", "b", "c"}, {"0.91.3", "c", "d"}]

    for {release, baseline, target} <- history do
      {:ok, rollout} =
        ImageRollouts.start_rollout(
          release,
          [%{line: @line, candidate_pool: @pool, baseline_image: image(baseline), target_image: image(target)}],
          mode: :expedited
        )

      ImageRolloutLine
      |> where(runner_image_rollout_id: ^rollout.id)
      |> Repo.update_all(set: [promoted_at: DateTime.utc_now(:second)])

      rollout |> Ecto.Changeset.change(status: :completed) |> Repo.update!()
    end

    stub(LineImages, :image, fn @line -> {:ok, image("d")} end)

    # The upcoming ConfigMap's data keys, as a release or the holds last wrote them.
    {:ok, upcoming} = Agent.start_link(fn -> %{@line => image("d")} end)
    stub(LineImages, :upcoming, fn -> {:ok, %{"data" => Agent.get(upcoming, & &1)}} end)

    stub(LineImages, :sync_upcoming, fn _config_map, staged, held ->
      Agent.update(upcoming, &Map.merge(&1, staged))
      send(test_pid, {:upcoming, staged, held})
      :ok
    end)

    stub(LineImages, :promote, fn line, image ->
      send(test_pid, {:promoted, line, image})
      :ok
    end)

    stub(ImageStaging, :holding, fn _image, _current -> {:ok, {1, 20}} end)
    %{upcoming: upcoming}
  end

  test "rolls back to an image two releases back, staging it until three quarters of the hosts hold it" do
    assert {:ok, %ImageLineHold{switched_at: nil, hosts_holding: 1, hosts_serving: 20}} =
             LineHolds.rollback_line(@line, image("b"), "marek@tuist.dev", "clone failures")

    assert_received {:upcoming, %{@line => staged}, %{@line => %{"image" => held, "reason" => "clone failures"}}}
    assert staged == image("b")
    assert held == image("b")
    refute_received {:promoted, _line, _image}
    refute ImageRollouts.withdrawn_image?(image("d"))

    stub(ImageStaging, :holding, fn image, current ->
      assert {image, current} == {image("b"), image("d")}
      {:ok, {15, 20}}
    end)

    LineHolds.sync()

    assert_received {:promoted, @line, promoted}
    assert promoted == image("b")
    assert %ImageLineHold{switched_at: %DateTime{}} = Repo.get_by(ImageLineHold, line: @line)
    assert ImageRollouts.withdrawn_image?(image("d"))
  end

  test "refuses an image the line never ran, and a second hold on a held line" do
    assert LineHolds.rollback_line(@line, image("e"), "marek@tuist.dev", "typo") == {:error, :not_in_history}
    assert LineHolds.rollback_line("bundle-26", image("b"), "marek@tuist.dev", "typo") == {:error, :invalid_line}

    assert {:ok, _hold} = LineHolds.rollback_line(@line, image("d"), "marek@tuist.dev", "hold it")
    assert LineHolds.rollback_line(@line, image("b"), "marek@tuist.dev", "again") == {:error, :already_held}
  end

  test "now switches at once and leaves Pods on the replaced image to the controller's pace" do
    assert {:ok, %ImageLineHold{switched_at: %DateTime{}, immediate: true}} =
             LineHolds.rollback_line(@line, image("a"), "marek@tuist.dev", "worse than waiting", now: true)

    assert_received {:promoted, @line, promoted}
    assert promoted == image("a")
    assert_received {:upcoming, staged, %{@line => _reason}}
    assert staged == %{}
    refute ImageRollouts.withdrawn_image?(image("d"))
  end

  test "takes the line out of the active rollout and ends the watch that would revert it" do
    watched = Repo.get_by!(ImageRolloutLine, line: @line, target_image: image("d"))
    watched |> Ecto.Changeset.change(watch_status: :watching) |> Repo.update!()

    {:ok, rollout} =
      ImageRollouts.start_rollout(
        "0.92.0",
        [%{line: @line, candidate_pool: @pool, baseline_image: image("d"), target_image: image("f")}],
        mode: :expedited
      )

    assert {:ok, _hold} = LineHolds.rollback_line(@line, image("c"), "marek@tuist.dev", "clone failures")

    assert %ImageRolloutLine{skipped_reason: "held by marek@tuist.dev: clone failures"} =
             Repo.get_by!(ImageRolloutLine, runner_image_rollout_id: rollout.id, line: @line)

    assert %ImageRolloutLine{watch_status: :cleared} = Repo.reload!(watched)
  end

  test "lifting a rollback that is still staging puts the line's upcoming image back" do
    assert {:ok, _hold} = LineHolds.rollback_line(@line, image("b"), "marek@tuist.dev", "clone failures")
    assert LineHolds.held?(@line)

    assert {:ok, %ImageLineHold{lifted_by: "ops@tuist.dev"}} = LineHolds.lift(@line, "ops@tuist.dev", "fixed in 0.92")

    assert_received {:upcoming, %{@line => restored}, held} when held == %{}
    assert restored == image("d")
    refute LineHolds.held?(@line)
    assert LineHolds.lift(@line, "ops@tuist.dev", "again") == {:error, :not_held}
  end

  test "writes the staged image once and reports a release run that overwrites it instead of fighting it",
       %{upcoming: upcoming} do
    assert {:ok, _hold} = LineHolds.rollback_line(@line, image("b"), "marek@tuist.dev", "clone failures")
    assert_received {:upcoming, %{@line => _staged}, _held}
    assert %ImageLineHold{upcoming_written_at: %DateTime{}} = Repo.get_by!(ImageLineHold, line: @line)

    LineHolds.sync()
    assert_received {:upcoming, staged, _held}
    assert staged == %{}
    assert LineHolds.stalled(:macos) == 0

    # A release run checked out before the hold announces its own image.
    Agent.update(upcoming, &Map.put(&1, @line, image("d")))
    LineHolds.sync()

    assert_received {:upcoming, staged, %{@line => %{"image" => held}}}
    assert staged == %{}
    assert held == image("b")
    assert %ImageLineHold{upcoming_lost_at: %DateTime{}} = Repo.get_by!(ImageLineHold, line: @line)
    assert LineHolds.stalled(:macos) == 1
    assert LineHolds.stalled(:linux) == 0

    # Lifting it leaves the release's image alone.
    assert {:ok, _hold} = LineHolds.lift(@line, "ops@tuist.dev", "release run cancelled")
    assert_received {:upcoming, staged, held} when held == %{}
    assert staged == %{}
  end
end
