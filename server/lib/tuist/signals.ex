defmodule Tuist.Signals do
  @moduledoc "The signal names shared by automation conditions and their delivery adapters."

  @project_events %{
    "build.failed" => "build_failed",
    "test_run.failed" => "test_run_failed",
    "preview.published" => "preview_published"
  }
  @regressions ~w(build_run_duration test_run_duration cache_hit_rate bundle_size)
  @test_changes %{
    marked_flaky: "marked_flaky",
    unmarked_flaky: "unmarked_flaky",
    muted: "state_changed_to_muted",
    skipped: "state_changed_to_skipped",
    unmuted: "state_changed_to_enabled",
    unskipped: "state_changed_to_enabled"
  }

  def project_events, do: Map.keys(@project_events)
  def project_monitors, do: Map.values(@project_events)
  def project_monitor(event), do: Map.fetch!(@project_events, event)
  def project_event?(monitor), do: monitor in project_monitors()
  def regressions, do: @regressions
  def regression?(monitor), do: monitor in @regressions
  def test_webhook, do: "test_case.updated"
  def test_mcp_event(:marked_flaky), do: "test_case.marked_flaky"
  def test_change(event), do: Map.get(@test_changes, event)
  def test_changes, do: @test_changes |> Map.values() |> Enum.uniq()
  def automation_events, do: Enum.map([:triggered, :recovered], &automation_event/1)
  def automation_event(phase) when phase in [:triggered, :recovered], do: "automation.#{phase}"
end
