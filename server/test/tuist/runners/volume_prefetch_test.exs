defmodule Tuist.Runners.VolumePrefetchTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Mimic
  import TuistTestSupport.Fixtures.AccountsFixtures

  alias Tuist.Kubernetes.Client, as: K8sClient
  alias Tuist.Repo
  alias Tuist.Runners.CacheVolumes
  alias Tuist.Runners.VolumePrefetch
  alias Tuist.Runners.WorkflowJob

  setup :verify_on_exit!

  @fleet "tuist-tuist-runners-fleet"

  setup do
    stub(K8sClient, :list_runner_pools, fn _namespace ->
      {:ok,
       [
         runner_pool("macos-26-6", @fleet),
         runner_pool("linux-4vcpu-16gb", "runners-linux")
       ]}
    end)

    :ok
  end

  defp runner_pool(name, fleet_selector) do
    %{"metadata" => %{"name" => name}, "spec" => %{"fleetSelector" => fleet_selector}}
  end

  @m2 %{"cpu" => "8", "memory" => "14Gi"}
  @m4 %{"cpu" => "12", "memory" => "28Gi"}

  defp fleet_node(name, fleet \\ @fleet, capacity \\ @m2, labels \\ %{}) do
    %{
      "metadata" => %{"name" => name, "labels" => Map.put(labels, "tuist.dev/fleet", fleet)},
      "status" => %{"capacity" => capacity}
    }
  end

  # A Linux host carries its CAPI node pool, and no `tuist.dev/fleet`.
  defp linux_node(name, capacity \\ @m2) do
    %{
      "metadata" => %{"name" => name, "labels" => %{"node.cluster.x-k8s.io/pool" => "runners-linux"}},
      "status" => %{"capacity" => capacity}
    }
  end

  defp stub_fleet(nodes) do
    stub(K8sClient, :get_node, fn name ->
      case Enum.find(nodes, &(get_in(&1, ["metadata", "name"]) == name)) do
        nil -> {:error, :not_found}
        node -> {:ok, node}
      end
    end)

    stub(K8sClient, :list_nodes, fn selector ->
      [label, value] = String.split(selector, "=")
      {:ok, %{"items" => Enum.filter(nodes, &(get_in(&1, ["metadata", "labels", label]) == value))}}
    end)
  end

  describe "node_for_service_account/2" do
    test "names the Node of a host's own ServiceAccount" do
      assert VolumePrefetch.node_for_service_account("tuist", "tart-kubelet-mac-01") == {:ok, "mac-01"}
    end

    test "refuses any other ServiceAccount" do
      assert VolumePrefetch.node_for_service_account("tuist-runners", "tart-kubelet-mac-01") == :error
      assert VolumePrefetch.node_for_service_account("tuist", "tuist-runners-controller") == :error
      assert VolumePrefetch.node_for_service_account("tuist", "tart-kubelet-") == :error
    end
  end

  describe "for_node/2" do
    test "lists the saved custom volumes jobs used on the host class to every Node of it" do
      custom = %{
        kind: "custom",
        id: "11111111-1111-4111-8111-111111111111",
        account_id: 1,
        scope: String.duplicate("s", 64),
        generation: 2,
        image_digest: String.duplicate("a", 40),
        content_digest: String.duplicate("c", 64),
        reason: "prewarm"
      }

      stub_fleet([fleet_node("mac-01"), fleet_node("mac-02"), fleet_node("m4-01", @fleet, @m4)])

      expect(CacheVolumes, :prefetch_heads, 2, fn "macos", nodes, %DateTime{}, opts ->
        assert Enum.sort(nodes) == ["mac-01", "mac-02"]
        assert opts[:node] in ["mac-01", "mac-02"]
        assert opts[:weights] == %{"mac-01" => 1, "mac-02" => 1}
        [custom]
      end)

      assert VolumePrefetch.for_node("mac-01", :macos) == [custom]
      assert VolumePrefetch.for_node("mac-02", :macos) == [custom]
    end

    test "weighs the Nodes of the class by the cache capacity they advertise" do
      capacity = &%{"tuist.dev/cache-volume-capacity-gib" => &1}

      stub_fleet([
        fleet_node("mac-01", @fleet, @m2, capacity.("512")),
        fleet_node("mac-02", @fleet, @m2, capacity.("240"))
      ])

      expect(CacheVolumes, :prefetch_heads, fn "macos", _nodes, %DateTime{}, opts ->
        assert opts == [node: "mac-01", weights: %{"mac-01" => 512, "mac-02" => 240}]
        []
      end)

      assert VolumePrefetch.for_node("mac-01", :macos) == []
    end

    test "weighs the Nodes equally while one advertises no capacity" do
      stub_fleet([
        fleet_node("mac-01", @fleet, @m2, %{"tuist.dev/cache-volume-capacity-gib" => "512"}),
        fleet_node("mac-02")
      ])

      expect(CacheVolumes, :prefetch_heads, fn "macos", _nodes, %DateTime{}, opts ->
        assert opts[:weights] == %{"mac-01" => 1, "mac-02" => 1}
        []
      end)

      assert VolumePrefetch.for_node("mac-01", :macos) == []
    end

    test "lists a Linux fleet's HEADs from every Node of it, whatever its capacity" do
      stub_fleet([linux_node("linux-01"), linux_node("linux-02", @m4), fleet_node("mac-01")])

      expect(CacheVolumes, :prefetch_heads, fn "linux", nodes, %DateTime{}, opts ->
        assert Enum.sort(nodes) == ["linux-01", "linux-02"]
        assert opts[:node] == "linux-01"
        []
      end)

      assert VolumePrefetch.for_node("linux-01", :linux) == []
    end

    test "starts a Linux fleet's list with the job images its image pools ran most this week" do
      image_pool = "tuist-runner-pool-linux-4vcpu-16gb-images"

      stub(K8sClient, :list_runner_pools, fn _namespace ->
        {:ok,
         [runner_pool("tuist-runner-pool-linux-4vcpu-16gb", "runners-linux"), runner_pool(image_pool, "runners-linux")]}
      end)

      stub_fleet([linux_node("linux-01"), fleet_node("mac-01")])
      account = account_fixture()
      now = DateTime.utc_now()
      digest = fn c -> "ghcr.io/acme/#{c}@sha256:" <> String.duplicate(c, 64) end

      for {image, fleet, status, conclusion, enqueued_at} <- [
            # Two jobs, the busiest image.
            {digest.("a"), image_pool, "completed", "success", DateTime.add(now, -3, :day)},
            {digest.("a"), image_pool, "running", nil, DateTime.add(now, -3, :day)},
            # One job each: the more recent wins the tie.
            {digest.("b"), image_pool, "completed", "failure", DateTime.add(now, -1, :hour)},
            {digest.("c"), image_pool, "claimed", nil, DateTime.add(now, -2, :day)},
            # Out of the limit of three.
            {digest.("d"), image_pool, "completed", "success", DateTime.add(now, -6, :day)},
            # Not served demand, too old, or not an image pool's.
            {digest.("e"), image_pool, "queued", nil, now},
            {digest.("e"), image_pool, "completed", "cancelled", now},
            {digest.("e"), image_pool, "completed", "skipped", now},
            {digest.("e"), image_pool, "completed", "success", DateTime.add(now, -8, :day)},
            {digest.("e"), "tuist-runner-pool-linux-4vcpu-16gb", "completed", "success", now},
            # A tag the host could not reproduce.
            {"ghcr.io/acme/tagged:latest", image_pool, "completed", "success", now},
            {"ghcr.io/acme/tagged:latest", image_pool, "completed", "success", now}
          ] do
        Repo.insert!(%WorkflowJob{
          workflow_job_id: System.unique_integer([:positive]),
          account_id: account.id,
          fleet_name: fleet,
          repository: "acme/cli",
          workflow_name: "CI",
          job_name: "build",
          status: status,
          conclusion: conclusion,
          enqueued_at: enqueued_at,
          runner_image: image
        })
      end

      head = %{kind: "custom", id: "use"}
      stub(CacheVolumes, :prefetch_heads, fn _platform, _nodes, _now, _opts -> [head] end)

      assert VolumePrefetch.for_node("linux-01", :linux) ==
               Enum.map(["a", "b", "c"], &%{kind: "image", image: digest.(&1), reason: "recent"}) ++ [head]

      # Image pools run Linux jobs only.
      stub(K8sClient, :list_runner_pools, fn _namespace -> {:ok, [runner_pool("macos-26-6", @fleet)]} end)
      assert VolumePrefetch.for_node("mac-01", :macos) == [head]
    end

    test "answers nothing for a Node outside a fleet of the platform" do
      stub_fleet([linux_node("linux-01"), fleet_node("mac-01")])
      reject(&CacheVolumes.prefetch_heads/4)

      assert VolumePrefetch.for_node("linux-01", :macos) == []
      assert VolumePrefetch.for_node("mac-01", :linux) == []
    end

    test "answers nothing for a Node it cannot read" do
      stub(K8sClient, :get_node, fn "mac-01" -> {:error, :not_found} end)

      assert VolumePrefetch.for_node("mac-01", :macos) == []
    end
  end
end
