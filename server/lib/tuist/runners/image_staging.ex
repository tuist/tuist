defmodule Tuist.Runners.ImageStaging do
  @moduledoc """
  Whether the macOS hosts serving a runner image rollout's line hold its
  target image, so the line's candidate opens without a job waiting on a
  pull (`ImageRollouts.sync/0`). The rule is the deploy's staging gate's
  (`.github/scripts/runner-image-staging-gate.sh`).

  A host serves the line when it is Ready and schedulable and holds the
  line's baseline golden (`tuist.dev/golden-<hash>`, the first 16 hex of
  the image ref's SHA-256, as tart-kubelet names it). A host whose golden
  budget leaves the target out does not count: tart-kubelet labels the
  images its budget keeps (`tuist.dev/budget-golden-<hash>`), and a host
  with such labels but none for the target will never stage it. The line
  is staged once every serving host holds the target, or, an hour after
  the release was reported, three quarters of them; and at once when no
  host serves it.

  A Linux line is staged once its rollout exists:
  `linux-runner-image-release.yml` reports a Linux release only after its
  stage job waited for every Linux host to pull the image (up to an hour,
  `.github/scripts/linux-runner-image-stage.sh`).
  """
  alias Tuist.Kubernetes.Client
  alias Tuist.Runners.ImageRolloutLine

  @timeout_seconds 3600
  @read_timeout 15_000

  def staged?(:linux, %ImageRolloutLine{}, _since), do: true
  def staged?(:macos, %ImageRolloutLine{baseline_image: nil}, _since), do: true

  def staged?(:macos, %ImageRolloutLine{baseline_image: baseline, target_image: target}, %DateTime{} = since) do
    case Client.list_nodes(golden_label(baseline), timeout: @read_timeout) do
      {:ok, %{"items" => nodes}} -> staged_on?(nodes, target, since, DateTime.utc_now())
      _error -> false
    end
  end

  @doc """
  Whether a line regressed by its target can go back to its baseline
  without making jobs wait on a pull: three quarters of the Ready,
  schedulable hosts holding either image still hold the baseline's golden.
  tart-kubelet reaps the previous golden once a host holds the current one,
  so this is often false on macOS. Linux hosts keep the previous image in
  containerd's store and pull a Linux image in well under a minute.
  """
  def baseline_cached?(:linux, %ImageRolloutLine{baseline_image: baseline}), do: is_binary(baseline)
  def baseline_cached?(:macos, %ImageRolloutLine{baseline_image: nil}), do: false

  def baseline_cached?(:macos, %ImageRolloutLine{baseline_image: baseline, target_image: target}) do
    with {:ok, %{"items" => holding_baseline}} <- Client.list_nodes(golden_label(baseline), timeout: @read_timeout),
         {:ok, %{"items" => holding_target}} <- Client.list_nodes(golden_label(target), timeout: @read_timeout) do
      cached_on?(holding_baseline, holding_target)
    else
      _error -> false
    end
  end

  @doc false
  def cached_on?(holding_baseline, holding_target) do
    {holding, serving} = count_holding(holding_baseline, holding_target)
    holding > 0 and holding * 4 >= serving * 3
  end

  @doc """
  How far a line's hosts staged `image` while they run `current`: `{:ok,
  {holding, serving}}`, the Ready, schedulable hosts holding `image` among
  those holding either, counted as `baseline_cached?/2` counts. A rolled
  back line (`LineHolds`) switches once three quarters hold it.
  """
  def holding(image, current) do
    with {:ok, %{"items" => holding_image}} <- Client.list_nodes(golden_label(image), timeout: @read_timeout),
         {:ok, %{"items" => holding_current}} <- Client.list_nodes(golden_label(current), timeout: @read_timeout) do
      {:ok, count_holding(holding_image, holding_current)}
    end
  end

  @doc false
  def count_holding(holding_image, holding_other) do
    names = fn nodes -> nodes |> Enum.filter(&serving?/1) |> MapSet.new(&get_in(&1, ["metadata", "name"])) end
    image = names.(holding_image)
    {MapSet.size(image), image |> MapSet.union(names.(holding_other)) |> MapSet.size()}
  end

  defp serving?(node), do: ready?(node) and get_in(node, ["spec", "unschedulable"]) != true

  @doc false
  def staged_on?(nodes, target, since, now) do
    held = golden_label(target)
    kept = budget_label(target)

    serving =
      Enum.filter(nodes, fn node ->
        labels = get_in(node, ["metadata", "labels"]) || %{}
        ready?(node) and get_in(node, ["spec", "unschedulable"]) != true and keeps?(labels, kept)
      end)

    holding = Enum.count(serving, &(get_in(&1, ["metadata", "labels", held]) != nil))

    cond do
      holding == length(serving) -> true
      DateTime.diff(now, since, :second) >= @timeout_seconds -> holding * 4 >= length(serving) * 3
      true -> false
    end
  end

  def golden_label(image), do: "tuist.dev/golden-" <> hash(image)

  defp budget_label(image), do: "tuist.dev/budget-golden-" <> hash(image)

  defp hash(image), do: :sha256 |> :crypto.hash(image) |> Base.encode16(case: :lower) |> binary_part(0, 16)

  defp keeps?(labels, kept) do
    Map.has_key?(labels, kept) or not Enum.any?(Map.keys(labels), &String.starts_with?(&1, "tuist.dev/budget-golden-"))
  end

  defp ready?(node) do
    node
    |> get_in(["status", "conditions"])
    |> List.wrap()
    |> Enum.any?(&match?(%{"type" => "Ready", "status" => "True"}, &1))
  end
end
