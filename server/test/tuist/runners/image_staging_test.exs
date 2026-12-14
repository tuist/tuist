defmodule Tuist.Runners.ImageStagingTest do
  use ExUnit.Case, async: true

  alias Tuist.Runners.ImageStaging

  @target "ghcr.io/tuist/tuist-runner@sha256:" <> String.duplicate("b", 64)
  @other "ghcr.io/tuist/tuist-runner@sha256:" <> String.duplicate("c", 64)
  @since ~U[2026-12-08 10:00:00Z]

  defp host(labels, opts \\ []) do
    %{
      "metadata" => %{"labels" => labels},
      "spec" => %{"unschedulable" => Keyword.get(opts, :unschedulable, false)},
      "status" => %{"conditions" => [%{"type" => "Ready", "status" => Keyword.get(opts, :ready, "True")}]}
    }
  end

  defp holds(image), do: %{ImageStaging.golden_label(image) => "true"}
  defp keeps(image), do: %{String.replace(ImageStaging.golden_label(image), "golden-", "budget-golden-") => "true"}

  defp staged?(nodes, minutes),
    do: ImageStaging.staged_on?(nodes, @target, @since, DateTime.add(@since, minutes, :minute))

  test "the label hashes the image ref as tart-kubelet names goldens" do
    hash = :sha256 |> :crypto.hash(@target) |> Base.encode16(case: :lower) |> binary_part(0, 16)
    assert ImageStaging.golden_label(@target) == "tuist.dev/golden-" <> hash
  end

  test "staged once every serving host holds the target" do
    assert staged?([host(holds(@target)), host(holds(@target))], 1)
    refute staged?([host(holds(@target)), host(%{})], 1)
  end

  test "after an hour, three quarters of the serving hosts are enough" do
    nodes = [host(holds(@target)), host(holds(@target)), host(holds(@target)), host(%{})]
    refute staged?(nodes, 59)
    assert staged?(nodes, 60)
    refute staged?(Enum.drop(nodes, 1), 60)
  end

  test "hosts that are not ready, cordoned, or whose budget leaves the target out do not count" do
    assert staged?(
             [
               host(holds(@target)),
               host(%{}, ready: "False"),
               host(%{}, unschedulable: true),
               host(keeps(@other))
             ],
             1
           )

    # A host whose budget keeps the target still has to stage it.
    refute staged?([host(holds(@target)), host(keeps(@target))], 1)
  end

  test "a line no host serves is staged" do
    assert staged?([], 1)
  end
end
