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

  test "a candidate copies its line's pool on the new image, with no warm runner and no Helm ownership" do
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
    assert scaling == %{"minWarmPoolFloor" => 0, "holdRecentPeak" => false}
    assert manifest["spec"]["replicas"] == 0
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
         pool("bundle-27-moved", line_labels("stacked"), %{"image" => @new}),
         pool("sandbox-warm-bundle-27", line_labels("stacked", %{"tuist.dev/macos-sandbox-warm" => "true"}))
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

  test "the upcoming images take a held line's staged image and the holds, and nothing when they already say so" do
    config_map = %{
      "metadata" => %{"annotations" => %{"tuist.dev/runner-image-release" => "0.91.3"}},
      "data" => %{"bundle-26.stacked" => @new, "bundle-27.stacked" => @new}
    }

    assert LineImages.upcoming_operations(config_map, %{"bundle-26.stacked" => @old}, %{
             "bundle-26.stacked" => %{"image" => @old, "reason" => "why"}
           }) ==
             [
               %{"op" => "add", "path" => "/data/bundle-26.stacked", "value" => @old},
               %{
                 "op" => "add",
                 "path" => "/metadata/annotations/tuist.dev~1runner-image-held-lines",
                 "value" => JSON.encode!(%{"bundle-26.stacked" => %{"image" => @old, "reason" => "why"}})
               }
             ]

    synced =
      config_map
      |> put_in(["data", "bundle-26.stacked"], @old)
      |> put_in(
        ["metadata", "annotations", "tuist.dev/runner-image-held-lines"],
        JSON.encode!(%{"bundle-26.stacked" => %{"image" => @old, "reason" => "why"}})
      )

    assert LineImages.upcoming_operations(synced, %{"bundle-26.stacked" => @old}, %{
             "bundle-26.stacked" => %{"image" => @old, "reason" => "why"}
           }) == []
  end

  test "opening a candidate that is still being deleted is refused until it is gone" do
    line_pool = pool("pool-bundle-27", line_labels("stacked"))
    test_pid = self()

    stub(Client, :get_runner_pool, fn
      "tuist-runners", "pool-bundle-27" ->
        {:ok, line_pool}

      "tuist-runners", "pool-bundle-27-candidate" ->
        {:ok, %{"metadata" => %{"name" => "pool-bundle-27-candidate", "deletionTimestamp" => "2026-12-16T17:58:01Z"}}}
    end)

    stub(Client, :apply, fn manifest ->
      send(test_pid, {:applied, manifest["metadata"]["name"]})
      {:ok, manifest}
    end)

    assert LineImages.open_candidate("pool-bundle-27-candidate", @new) == {:error, :candidate_terminating}
    refute_received {:applied, _name}

    stub(Client, :get_runner_pool, fn
      "tuist-runners", "pool-bundle-27" -> {:ok, line_pool}
      "tuist-runners", "pool-bundle-27-candidate" -> {:error, :not_found}
    end)

    assert LineImages.open_candidate("pool-bundle-27-candidate", @new) == :ok
    assert_received {:applied, "pool-bundle-27-candidate"}
  end

  test "a Linux candidate keeps no runner warm and starts with none" do
    line_pool =
      pool("pool-linux-4vcpu-16gb", %{"tuist.dev/shape" => "4vcpu-16gb", "tuist.dev/os-default" => "true"}, %{
        "os" => "linux",
        "replicas" => 2,
        "dispatchLabel" => "shape-linux-4vcpu-16gb"
      })

    assert %{"spec" => spec} =
             LineImages.candidate_manifest(line_pool, "tuist-runners", "pool-linux-4vcpu-16gb-candidate", @new)

    assert spec["replicas"] == 0
    assert spec["dispatchLabel"] == "shape-linux-4vcpu-16gb-candidate"
    assert spec["autoscaling"] == %{"minWarmPoolFloor" => 0, "holdRecentPeak" => false}
  end

  test "promoting a Linux line moves only the default Ubuntu release's pool of its shape" do
    test_pid = self()
    linux = &pool(&1, &2, Map.merge(%{"os" => "linux"}, &3))
    default = %{"tuist.dev/shape" => "4vcpu-16gb", "tuist.dev/os-default" => "true"}

    stub(Client, :get, fn _path, _opts -> {:error, :not_found} end)

    stub(Client, :apply, fn %{"kind" => "ConfigMap", "data" => data} ->
      send(test_pid, {:recorded, data})
      {:ok, %{}}
    end)

    stub(Client, :list_runner_pools, fn "tuist-runners" ->
      {:ok,
       [
         linux.("linux-4vcpu-16gb", default, %{}),
         linux.("linux-4vcpu-16gb-candidate", Map.put(default, "tuist.dev/runner-image-candidate", "true"), %{}),
         linux.("linux-4vcpu-16gb-ubuntu-22-04", %{"tuist.dev/shape" => "4vcpu-16gb"}, %{}),
         linux.("linux-4vcpu-16gb-images", %{"tuist.dev/shape" => "4vcpu-16gb"}, %{"imagePool" => true}),
         linux.("linux-8vcpu-32gb", %{default | "tuist.dev/shape" => "8vcpu-32gb"}, %{}),
         pool("bundle-27", line_labels("stacked", %{"tuist.dev/shape" => "4vcpu-16gb"}))
       ]}
    end)

    stub(Client, :patch, fn "/apis/tuist.dev/v1alpha1/namespaces/tuist-runners/runnerpools/" <> name, _ops, _opts ->
      send(test_pid, {:moved, name})
      {:ok, %{}}
    end)

    assert :ok = LineImages.promote("linux.4vcpu-16gb", @new)

    assert_received {:recorded, %{"linux.4vcpu-16gb" => @new}}
    assert_received {:moved, "linux-4vcpu-16gb"}
    refute_received {:moved, _other}
  end

  test "a line that names no variant is refused before anything is written" do
    reject(&Client.apply/1)
    assert {:error, {:invalid_line, "bundle-27"}} = LineImages.promote("bundle-27", @new)
    assert {:error, {:invalid_line, "bundle-27"}} = LineImages.pin(%{"bundle-27" => @new})
    assert {:error, {:invalid_line, "linux.large"}} = LineImages.pin(%{"linux.large" => @new})
  end

  test "an image that is not a ghcr.io/tuist image pinned by digest is refused before anything is written" do
    reject(&Client.apply/1)
    reject(&Client.patch/3)
    reject(&Client.list_runner_pools/1)
    stub(Client, :get, fn _path, _opts -> {:error, :not_found} end)

    for image <- [
          "ghcr.io/tuist/runner:latest",
          "ghcr.io/other/runner@sha256:" <> String.duplicate("b", 64),
          @new <> "\nx"
        ] do
      assert {:error, {:invalid_image, "bundle-27.stacked"}} = LineImages.pin(%{"bundle-27.stacked" => image})
      assert {:error, {:invalid_image, "bundle-27.stacked"}} = LineImages.promote("bundle-27.stacked", image)
    end
  end
end
