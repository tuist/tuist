defmodule Tuist.Runners.LineImagesTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Environment
  alias Tuist.Kubernetes.Client
  alias Tuist.Runners.LineImages

  @old "ghcr.io/tuist/runner@sha256:" <> String.duplicate("a", 64)
  @new "ghcr.io/tuist/runner@sha256:" <> String.duplicate("b", 64)

  setup do
    stub(Environment, :runners_namespace, fn -> "tuist-runners" end)
    :ok
  end

  defp pool(name, labels, extra \\ %{}) do
    %{
      "metadata" => %{"name" => name, "labels" => labels},
      "spec" =>
        Map.merge(
          %{
            "image" => @old,
            "dispatchLabel" => "shape-macos-ber1-bundle-27",
            "autoscaling" => %{"minWarmPoolFloor" => 4, "holdRecentPeak" => true, "maxLearnedWarmPoolFloor" => 8}
          },
          extra
        )
    }
  end

  defp line_labels(variant, extra \\ %{}) do
    Map.merge(
      %{"tuist.dev/xcode-bundle" => "bundle-27", "tuist.dev/runner-image-variant" => variant},
      extra
    )
  end

  test "a candidate copies its line's pool on the new image, with at most one warm runner and no Helm ownership" do
    line_pool =
      pool(
        "pool-bundle-27",
        line_labels("stacked", %{
          "app.kubernetes.io/managed-by" => "Helm",
          "tuist.dev/macos-sandbox-template" => "true",
          "tuist.dev/managed-by" => "helm"
        })
      )

    manifest = LineImages.candidate_manifest(line_pool, "tuist-runners", "pool-bundle-27-candidate", @new)

    assert %{
             "metadata" => %{"name" => "pool-bundle-27-candidate", "namespace" => "tuist-runners", "labels" => labels},
             "spec" => %{
               "image" => @new,
               "dispatchLabel" => "shape-macos-ber1-bundle-27-candidate",
               "autoscaling" => scaling
             }
           } = manifest

    assert labels["tuist.dev/xcode-bundle"] == "bundle-27"
    assert labels["tuist.dev/managed-by"] == "server"
    assert labels["tuist.dev/runner-image-candidate"] == "true"
    refute Map.has_key?(labels, "app.kubernetes.io/managed-by")
    refute Map.has_key?(labels, "tuist.dev/macos-sandbox-template")
    assert scaling == %{"minWarmPoolFloor" => 1, "holdRecentPeak" => false}
  end

  test "promoting records the image, then moves every shape of the line and no other pool" do
    test_pid = self()

    stub(Client, :get, fn "/api/v1/namespaces/tuist-runners/configmaps/tuist-runner-line-images", _opts ->
      {:ok, %{"data" => %{"26.6.standalone" => @old}}}
    end)

    stub(Client, :apply, fn %{"kind" => "ConfigMap", "data" => data} ->
      send(test_pid, {:recorded, data})
      {:ok, %{}}
    end)

    stub(Client, :list_runner_pools, fn "tuist-runners" ->
      {:ok,
       [
         pool("bundle-27", line_labels("stacked")),
         pool("bundle-27-16vcpu", line_labels("stacked")),
         pool("bundle-27-candidate", line_labels("stacked", %{"tuist.dev/runner-image-candidate" => "true"})),
         pool("bundle-27-standalone", line_labels("standalone")),
         pool("xcode-26-6", %{"tuist.dev/xcode-version" => "26.6", "tuist.dev/runner-image-variant" => "stacked"}),
         pool("bundle-27-moved", line_labels("stacked"), %{"image" => @new})
       ]}
    end)

    stub(Client, :patch, fn "/apis/tuist.dev/v1alpha1/namespaces/tuist-runners/runnerpools/" <> name,
                            [%{"op" => "replace", "path" => "/spec/image", "value" => @new}],
                            _opts ->
      send(test_pid, {:moved, name})
      {:ok, %{}}
    end)

    assert :ok = LineImages.promote("bundle-27.stacked", @new)

    assert_received {:recorded, %{"26.6.standalone" => @old, "bundle-27.stacked" => @new}}
    assert_received {:moved, "bundle-27"}
    assert_received {:moved, "bundle-27-16vcpu"}
    refute_received {:moved, _other}
  end

  test "a line that names no variant is refused before anything is written" do
    reject(&Client.apply/1)
    assert {:error, {:invalid_line, "bundle-27"}} = LineImages.promote("bundle-27", @new)
    assert {:error, {:invalid_line, "bundle-27"}} = LineImages.pin(%{"bundle-27" => @new})
  end
end
