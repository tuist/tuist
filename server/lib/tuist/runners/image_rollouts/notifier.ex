defmodule Tuist.Runners.ImageRollouts.Notifier do
  @moduledoc """
  Best-effort Slack context when a runner image rollout pauses or its
  post-promotion check finds a line regressed, as
  `Tuist.Kura.Rollouts.Notifier` does for Kura.

  Grafana alerts on `tuist_runners_image_rollout_attention` and is the
  paging authority; this is color, not detection. Delivery runs in a
  detached task, so a webhook failure never fails a tick, and a missing
  webhook URL turns it off.
  """
  alias Tuist.Environment
  alias Tuist.Runners.ImageRollout

  def notify(event, %ImageRollout{} = rollout, metadata) do
    case Environment.ops_slack_webhook_url() do
      url when is_binary(url) and url != "" ->
        text = message(event, rollout, metadata)
        Tuist.Tasks.run_async(fn -> Req.post(url, json: %{text: text}, retry: false, receive_timeout: 5_000) end)
        :ok

      _ ->
        :ok
    end
  end

  defp message(:paused, rollout, metadata) do
    "Runner image rollout paused: #{name(rollout)} (#{metadata[:reason]}#{line(metadata)}) in #{Environment.env()}"
  end

  defp message(:reverted, rollout, metadata) do
    "Runner image rollout: #{name(rollout)} regressed #{metadata[:line]}; the line is back on its previous image " <>
      "in #{Environment.env()}#{outcomes(metadata)}"
  end

  defp message(:regressed, rollout, metadata) do
    "Runner image rollout: #{name(rollout)} regressed #{metadata[:line]} and its previous image is no longer on " <>
      "the hosts, so the line stays on it in #{Environment.env()}. Release a fix or re-pin the line by hand" <>
      outcomes(metadata)
  end

  defp name(rollout), do: "`#{rollout.platform} #{rollout.release}`"

  defp line(%{line: line}) when is_binary(line), do: ", #{line}"
  defp line(_metadata), do: ""

  defp outcomes(%{candidate: %{jobs: cj, failures: cf}, control: %{jobs: kj, failures: kf, expected_rate: rate}}),
    do:
      " (#{cf}/#{cj} jobs failed on it against #{kf}/#{kj} the week before; " <>
        "the same accounts' own rates expected #{Float.round(rate * 100, 1)}%)"

  defp outcomes(%{candidate: %{jobs: cj, failures: cf}, control: %{jobs: kj, failures: kf}}),
    do: " (#{cf}/#{cj} jobs failed on it against #{kf}/#{kj} the week before)"

  defp outcomes(_metadata), do: ""
end
