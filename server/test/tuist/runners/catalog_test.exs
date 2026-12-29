defmodule Tuist.Runners.CatalogTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Runners.Catalog

  describe "billing_multiplier/3" do
    test "each platform's baseline machine is exactly one compute unit" do
      assert Catalog.billing_multiplier(:linux, 2, 8) == Catalog.compute_unit_basis_points()
      assert Catalog.billing_multiplier(:macos, 8, 24) == Catalog.compute_unit_basis_points()
    end

    test "doubling both resources doubles the multiplier" do
      assert Catalog.billing_multiplier(:linux, 4, 16) == 2 * Catalog.billing_multiplier(:linux, 2, 8)
      assert Catalog.billing_multiplier(:linux, 8, 32) == 4 * Catalog.billing_multiplier(:linux, 2, 8)
      assert Catalog.billing_multiplier(:macos, 16, 48) == 2 * Catalog.billing_multiplier(:macos, 8, 24)
    end

    test "weights CPU more heavily than memory" do
      # Same total resources rebalanced toward CPU has to cost more, since
      # CPU is roughly two thirds of a machine's cost.
      assert Catalog.billing_multiplier(:linux, 4, 8) > Catalog.billing_multiplier(:linux, 2, 16)
    end

    test "carries no platform premium, so each platform's Price sets its own rate" do
      # The premium lives in the Stripe Price, not the multiplier. A macOS
      # unit and a Linux unit are each one minute on their own baseline, so
      # the same shape weighs less on the platform whose baseline is bigger.
      assert Catalog.billing_multiplier(:macos, 2, 8) < Catalog.billing_multiplier(:linux, 2, 8)
    end
  end

  describe "fleet_name_prefixes/1" do
    test "Linux covers both legacy and shape-catalog pool naming" do
      # Both prefixes are what `runner_jobs.fleet_name` can carry on a
      # Linux row — the platform filter and the analytics grouping
      # rely on this list to recognise profile-dispatched jobs (their
      # fleet name comes from `Catalog.pool_name/1`).
      prefixes = Catalog.fleet_name_prefixes(:linux)

      assert "linux-" in prefixes
      assert "#{Tuist.Environment.runners_linux_pool_name_prefix()}-" in prefixes
      # `String.starts_with?/2` accepts a list of prefixes — the
      # filter/grouping callers depend on that calling convention.
      assert String.starts_with?(
               Catalog.pool_name(%{platform: :linux, vcpus: 4, memory_gb: 16}),
               prefixes
             )

      assert String.starts_with?("linux-amd64", prefixes)
      refute String.starts_with?("macos-arm64", prefixes)
    end

    test "macOS covers both legacy and Xcode-catalog pool naming" do
      prefixes = Catalog.fleet_name_prefixes(:macos)

      assert "macos-" in prefixes
      assert "#{Tuist.Environment.runners_macos_pool_name_prefix()}-" in prefixes
      # A profile-dispatched macOS fleet name should start with one of these.
      assert String.starts_with?(
               Catalog.pool_name(%{platform: :macos, xcode_version: "26.5"}),
               prefixes
             )

      assert String.starts_with?("macos-26-5", prefixes)
      refute String.starts_with?("linux-amd64", prefixes)
    end
  end

  describe "pool_name/1" do
    test ":linux profile resolves to `<prefix>-<vcpus>vcpu-<memory_gb>gb`" do
      assert Catalog.pool_name(%{platform: :linux, vcpus: 4, memory_gb: 16}) ==
               "#{Tuist.Environment.runners_linux_pool_name_prefix()}-4vcpu-16gb"
    end

    test ":macos profile resolves to `<prefix>-<xcode-dashes>`" do
      assert Catalog.pool_name(%{platform: :macos, xcode_version: "26.5"}) ==
               "#{Tuist.Environment.runners_macos_pool_name_prefix()}-26-5"

      assert Catalog.pool_name(%{platform: :macos, xcode_version: "26.4.1"}) ==
               "#{Tuist.Environment.runners_macos_pool_name_prefix()}-26-4-1"

      assert Catalog.pool_name(%{platform: :macos, xcode_version: "26.3"}) ==
               "#{Tuist.Environment.runners_macos_pool_name_prefix()}-26-3"

      assert Catalog.pool_name(%{platform: :macos, xcode_version: "26.1.1"}) ==
               "#{Tuist.Environment.runners_macos_pool_name_prefix()}-26-1-1"

      assert Catalog.pool_name(%{platform: :macos, xcode_version: "26.0.1"}) ==
               "#{Tuist.Environment.runners_macos_pool_name_prefix()}-26-0-1"
    end

    test ":macos default shape keeps the shape-free pool name" do
      # The pools that existed before the catalog gained a second macOS
      # shape must not be renamed: a `queued` row's `fleet_name` is what a
      # runner claims against, so a rename strands in-flight work.
      default = Catalog.default_shape(:macos)

      assert Catalog.pool_name(%{
               platform: :macos,
               xcode_version: "26.5",
               vcpus: default.vcpus,
               memory_gb: default.memory_gb
             }) == "#{Tuist.Environment.runners_macos_pool_name_prefix()}-26-5"
    end

    test ":macos non-default shapes append the shape key" do
      shape = non_default_macos_shape()

      assert Catalog.pool_name(%{
               platform: :macos,
               xcode_version: "26.5",
               vcpus: shape.vcpus,
               memory_gb: shape.memory_gb
             }) ==
               "#{Tuist.Environment.runners_macos_pool_name_prefix()}-26-5-#{shape.vcpus}vcpu-#{shape.memory_gb}gb"
    end
  end

  describe "macOS releases in pool names" do
    test "a macOS release other than Tahoe goes between the Xcode and the shape" do
      prefix = Tuist.Environment.runners_macos_pool_name_prefix()
      shape = non_default_macos_shape()
      profile = %{platform: :macos, xcode_version: "27.2", vcpus: shape.vcpus, memory_gb: shape.memory_gb}

      assert Catalog.pool_name(Map.put(profile, :os_version, "macos-27")) ==
               "#{prefix}-27-2-macos-27-#{shape.vcpus}vcpu-#{shape.memory_gb}gb"

      assert Catalog.pool_name(Map.put(profile, :os_version, "macos-26")) ==
               "#{prefix}-27-2-#{shape.vcpus}vcpu-#{shape.memory_gb}gb"

      assert Catalog.pool_name(Map.put(profile, :os_version, nil)) ==
               "#{prefix}-27-2-#{shape.vcpus}vcpu-#{shape.memory_gb}gb"
    end

    test "a beta channel shortens to -b only in front of a macOS release, matching the chart" do
      prefix = Tuist.Environment.runners_macos_pool_name_prefix()
      shape = non_default_macos_shape()
      profile = %{platform: :macos, xcode_version: "27.3-beta", vcpus: shape.vcpus, memory_gb: shape.memory_gb}

      assert Catalog.pool_name(Map.put(profile, :os_version, "macos-27")) ==
               "#{prefix}-27-3-b-macos-27-#{shape.vcpus}vcpu-#{shape.memory_gb}gb"

      assert Catalog.pool_name(Map.put(profile, :os_version, "macos-26")) ==
               "#{prefix}-27-3-beta-#{shape.vcpus}vcpu-#{shape.memory_gb}gb"

      assert Catalog.pool_name(%{platform: :macos, xcode_version: "27.3-beta", os_version: "macos-27"}) ==
               "#{prefix}-27-3-b-macos-27"
    end

    test "Tahoe stands in for a profile without a macOS release" do
      assert [%{os_version: "macos-27", label: "Golden Gate"}, %{os_version: "macos-26", label: "Tahoe", default?: true}] =
               Catalog.macos_os_versions()

      assert Catalog.xcode_versions_for_macos(nil) == Catalog.xcode_versions_for_macos("macos-26")
      assert Catalog.xcode_versions_for_macos("macos-28") == []
    end

    test "the version label names the point release the images run when Helm passes one" do
      assert [%{product_version: "27.2"}, %{os_version: "macos-26"} = tahoe] =
               Catalog.parse_macos_os_versions_json(
                 ~s([{"osVersion":"macos-27","productVersion":"27.2"},{"osVersion":"macos-26","default":true}])
               )

      refute Map.has_key?(tahoe, :product_version)

      assert [%{version_label: "macOS 27.2"}, %{version_label: "macOS 26.6.2"}] = Catalog.macos_os_versions()
    end
  end

  describe "os_versions/0 and Linux pool names" do
    # The test config lists ubuntu-24.04 (default) and ubuntu-22.04.
    test "lists Ubuntu releases newest first with display labels" do
      assert [
               %{os_version: "ubuntu-24.04", tag: "ubuntu-24-04", label: "Ubuntu 24.04", default?: true},
               %{os_version: "ubuntu-22.04", tag: "ubuntu-22-04", label: "Ubuntu 22.04", default?: false}
             ] = Catalog.os_versions()
    end

    test "the default OS keeps the shape-only pool name, so queued jobs and pools from before OS selection match" do
      prefix = Tuist.Environment.runners_linux_pool_name_prefix()
      base = %{platform: :linux, vcpus: 4, memory_gb: 16}

      assert Catalog.pool_name(Map.put(base, :os_version, "ubuntu-24.04")) == "#{prefix}-4vcpu-16gb"
      assert Catalog.pool_name(Map.put(base, :os_version, nil)) == "#{prefix}-4vcpu-16gb"
    end

    test "another OS appends its tag to the shape pool name" do
      assert Catalog.pool_name(%{platform: :linux, vcpus: 4, memory_gb: 16, os_version: "ubuntu-22.04"}) ==
               "#{Tuist.Environment.runners_linux_pool_name_prefix()}-4vcpu-16gb-ubuntu-22-04"
    end

    test "resolves resources for every shape on every OS" do
      for shape <- Catalog.shapes(:linux), os <- ["ubuntu-24.04", "ubuntu-22.04"] do
        fleet_name =
          Catalog.pool_name(%{platform: :linux, vcpus: shape.vcpus, memory_gb: shape.memory_gb, os_version: os})

        assert Catalog.resources_for_fleet(fleet_name) ==
                 {:ok, %{platform: :linux, vcpus: shape.vcpus, memory_gb: shape.memory_gb}}
      end
    end

    test "parse_os_versions_json/1 decodes the Helm wire form" do
      assert [%{os_version: "ubuntu-24.04", default: true}, %{os_version: "ubuntu-22.04"}] =
               Catalog.parse_os_versions_json(
                 ~s([{"osVersion":"ubuntu-24.04","default":true},{"osVersion":"ubuntu-22.04"}])
               )

      assert :error = Catalog.parse_os_versions_json("{}")
      assert :error = Catalog.parse_os_versions_json(nil)
    end
  end

  describe "site_pool_name/1" do
    setup do
      prefix = Tuist.Environment.runners_macos_pool_name_prefix()
      shape = non_default_macos_shape()
      shape_key = "#{shape.vcpus}vcpu-#{shape.memory_gb}gb"

      stub(Tuist.Environment, :runners_site_pools, fn ->
        %{
          "tuist-runner-pool-ber1" => %{site: "ber1", platform: :macos},
          "#{prefix}-ber1-26-6" => %{site: "ber1", platform: :macos},
          "#{prefix}-ber1-26-6-#{shape_key}" => %{site: "ber1", platform: :macos},
          "#{prefix}-ams1-26-6" => %{site: "ams1", platform: :macos}
        }
      end)

      %{prefix: prefix, shape: shape, shape_key: shape_key}
    end

    test "names the same Xcode racked at a site, the first site by name of several", %{prefix: prefix} do
      assert Catalog.site_pool_name(%{platform: :macos, xcode_version: "26.6"}) == "#{prefix}-ams1-26-6"
    end

    test "keeps the shape suffix last, so the site pool resolves to its shape", %{
      prefix: prefix,
      shape: shape,
      shape_key: shape_key
    } do
      profile = %{platform: :macos, xcode_version: "26.6", vcpus: shape.vcpus, memory_gb: shape.memory_gb}
      site_pool = Catalog.site_pool_name(profile)

      assert site_pool == "#{prefix}-ber1-26-6-#{shape_key}"

      assert Catalog.resources_for_fleet(site_pool) ==
               {:ok, %{platform: :macos, vcpus: shape.vcpus, memory_gb: shape.memory_gb}}
    end

    test "answers nil for an Xcode no site racks" do
      assert Catalog.site_pool_name(%{platform: :macos, xcode_version: "26.5"}) == nil
    end

    test "answers nil for a Linux profile" do
      assert Catalog.site_pool_name(%{platform: :linux, vcpus: 4, memory_gb: 16}) == nil
    end
  end

  describe "resources_for_fleet/1" do
    test "resolves Linux pool names through the configured shape catalog" do
      Enum.each(Catalog.shapes(:linux), fn shape ->
        fleet_name = Catalog.pool_name(Map.put(shape, :platform, :linux))

        assert Catalog.resources_for_fleet(fleet_name) ==
                 {:ok, %{platform: :linux, vcpus: shape.vcpus, memory_gb: shape.memory_gb}}
      end)
    end

    test "measures demand on a shared pool in the smallest shape that runs on it" do
      shapes = Catalog.shapes(:linux)

      stub(Catalog, :shapes, fn
        :linux ->
          Enum.map(shapes, fn
            %{vcpus: 16, memory_gb: 32} = shape -> Map.put(shape, :runs_on, %{vcpus: 16, memory_gb: 64})
            shape -> shape
          end)

        platform ->
          Application.get_env(:tuist, :"runner_#{platform}_shapes", [])
      end)

      shared = Catalog.pool_name(%{platform: :linux, vcpus: 16, memory_gb: 64})
      own = Catalog.pool_name(%{platform: :linux, vcpus: 8, memory_gb: 32})

      assert Catalog.resources_for_fleet(shared) == {:ok, %{platform: :linux, vcpus: 16, memory_gb: 64}}
      assert Catalog.demand_resources_for_fleet(shared) == {:ok, %{platform: :linux, vcpus: 16, memory_gb: 32}}
      assert Catalog.demand_resources_for_fleet(own) == {:ok, %{platform: :linux, vcpus: 8, memory_gb: 32}}
    end

    test "uses platform defaults for legacy Linux and macOS rows" do
      linux = Catalog.default_shape(:linux)
      macos = Catalog.default_shape(:macos)

      assert Catalog.resources_for_fleet("linux-amd64") ==
               {:ok, %{platform: :linux, vcpus: linux.vcpus, memory_gb: linux.memory_gb}}

      assert Catalog.resources_for_fleet("macos-26-5") ==
               {:ok, %{platform: :macos, vcpus: macos.vcpus, memory_gb: macos.memory_gb}}
    end

    test "resolves a macOS pool name through the configured shape catalog" do
      default = Catalog.default_shape(:macos)
      shape = non_default_macos_shape()

      Enum.each([default, shape], fn s ->
        fleet_name =
          Catalog.pool_name(%{
            platform: :macos,
            xcode_version: "26.5",
            vcpus: s.vcpus,
            memory_gb: s.memory_gb
          })

        assert Catalog.resources_for_fleet(fleet_name) ==
                 {:ok, %{platform: :macos, vcpus: s.vcpus, memory_gb: s.memory_gb}}
      end)
    end

    test "does not infer resources from an unconfigured Linux pool suffix" do
      fleet_name = "#{Tuist.Environment.runners_linux_pool_name_prefix()}-999vcpu-999gb"

      assert Catalog.resources_for_fleet(fleet_name) == {:error, :invalid_resources}
    end

    test "resolves an operator-defined Linux pool from its configured resources" do
      fleet_name = "#{Tuist.Environment.runners_linux_pool_name_prefix()}-ubuntu-22-04"

      stub(Catalog, :linux_fleet_resources, fn ->
        [%{fleet_name: fleet_name, platform: :linux, vcpus: 6, memory_gb: 18}]
      end)

      assert Catalog.resources_for_fleet(fleet_name) ==
               {:ok, %{platform: :linux, vcpus: 6, memory_gb: 18}}
    end

    test "rejects an unknown fleet" do
      assert Catalog.resources_for_fleet("windows-large") == {:error, :invalid_resources}
    end
  end

  describe "parse_shapes_json/1" do
    test "parses the Helm-injected JSON into the config shape" do
      # The exact value the chart renders into TUIST_RUNNER_LINUX_SHAPES.
      json = ~s([{"memoryGb":2,"vcpus":1},{"default":true,"memoryGb":16,"vcpus":4}])

      assert [
               %{vcpus: 1, memory_gb: 2} = first,
               %{vcpus: 4, memory_gb: 16, default: true}
             ] = Catalog.parse_shapes_json(json)

      # Non-default entries don't carry a :default key.
      refute Map.has_key?(first, :default)
    end

    test "ignores unknown keys (e.g. per-shape autoscaling)" do
      json = ~s([{"vcpus":4,"memoryGb":16,"default":true,"autoscaling":{"minWarmPoolFloor":30}}])

      assert [%{vcpus: 4, memory_gb: 16, default: true}] = Catalog.parse_shapes_json(json)
    end

    test "returns :error on malformed JSON so the caller keeps the default" do
      assert :error = Catalog.parse_shapes_json("not json")
      assert :error = Catalog.parse_shapes_json("{}")
      assert :error = Catalog.parse_shapes_json(nil)
    end
  end

  describe "parse_linux_pools_json/1" do
    test "parses operator-defined pool resources" do
      json = ~s([{"name":"ubuntu-22-04","cpuMilli":5500,"memoryMB":17408}])

      assert Catalog.parse_linux_pools_json(json) == [
               %{name: "ubuntu-22-04", cpu_milli: 5500, memory_mb: 17_408}
             ]
    end

    test "rejects pools without positive resource values" do
      assert Catalog.parse_linux_pools_json(~s([{"name":"ubuntu","cpuMilli":0,"memoryMB":1024}])) == :error
      assert Catalog.parse_linux_pools_json("not json") == :error
    end
  end

  describe "parse_xcode_versions_json/1" do
    test "parses the Helm-injected JSON into the config shape" do
      json =
        """
        [
          {"xcodeVersion":"26.5","default":true},
          {"xcodeVersion":"26.4.1"},
          {"xcodeVersion":"26.3"},
          {"xcodeVersion":"26.0.1"}
        ]
        """

      assert [
               %{xcode_version: "26.5", default: true},
               %{xcode_version: "26.4.1"} = second,
               %{xcode_version: "26.3"} = third,
               %{xcode_version: "26.0.1"} = fourth
             ] = Catalog.parse_xcode_versions_json(json)

      refute Map.has_key?(second, :default)
      refute Map.has_key?(third, :default)
      refute Map.has_key?(fourth, :default)
    end

    test "returns :error on malformed JSON" do
      assert :error = Catalog.parse_xcode_versions_json("not json")
      assert :error = Catalog.parse_xcode_versions_json("{}")
      assert :error = Catalog.parse_xcode_versions_json(nil)
    end
  end

  describe "xcode_versions/0" do
    test "lists a stable release ahead of its prerelease channel" do
      stub_xcode_versions(["26.0.1", "27.0-beta", "26.5", "27.0", "26.4.1", "26.6", "26.3"])

      assert xcode_version_names() == ["27.0", "27.0-beta", "26.6", "26.5", "26.4.1", "26.3", "26.0.1"]
    end

    test "compares version segments numerically" do
      stub_xcode_versions(["26.9", "26.10", "26.2"])

      assert xcode_version_names() == ["26.10", "26.9", "26.2"]
    end

    test "lists a patch release ahead of its minor release" do
      stub_xcode_versions(["26.4", "26.3", "26.4.1"])

      assert xcode_version_names() == ["26.4.1", "26.4", "26.3"]
    end

    test "sorts unparseable versions last" do
      stub_xcode_versions(["nightly", "26.5", "26.x", "26.10"])

      names = xcode_version_names()

      assert Enum.take(names, 2) == ["26.10", "26.5"]
      assert names |> Enum.drop(2) |> Enum.sort() == ["26.x", "nightly"]
    end
  end

  describe "fleet_on_cluster_network?/1" do
    test "linux fleets are on the cluster network by default" do
      # The unset default is `linux`: kata Pods always ride the CNI,
      # while macOS Tart VMs need the per-env tailnet route first.
      assert Catalog.fleet_on_cluster_network?("linux-amd64")
      refute Catalog.fleet_on_cluster_network?("macos-26-5")
      refute Catalog.fleet_on_cluster_network?("unknown-fleet")
      refute Catalog.fleet_on_cluster_network?(nil)
    end

    test "macOS fleets qualify when the environment declares the tailnet route" do
      stub(Tuist.Environment, :runners_cluster_network_platforms, fn -> [:linux, :macos] end)

      assert Catalog.fleet_on_cluster_network?("linux-amd64")
      assert Catalog.fleet_on_cluster_network?("macos-26-5")
      assert Catalog.fleet_on_cluster_network?("#{Tuist.Environment.runners_macos_pool_name_prefix()}-26-5")
      # Unrecognized fleets still fail closed: a hard-override cache
      # URL handed to an unknown runtime breaks caching outright.
      refute Catalog.fleet_on_cluster_network?("windows-arm64")
    end

    test "an environment can turn the gate off entirely" do
      stub(Tuist.Environment, :runners_cluster_network_platforms, fn -> [] end)

      refute Catalog.fleet_on_cluster_network?("linux-amd64")
      refute Catalog.fleet_on_cluster_network?("macos-26-5")
    end
  end

  describe "site pools" do
    setup do
      stub(Tuist.Environment, :runners_site_pools, fn ->
        %{"tuist-runner-pool-ber1" => %{site: "ber1", platform: :macos}}
      end)

      :ok
    end

    test "a pool racked at a site takes its declared platform, whatever its name" do
      assert Catalog.fleet_platform("tuist-runner-pool-ber1") == :macos
      assert Catalog.fleet_site("tuist-runner-pool-ber1") == "ber1"
    end

    test "other fleets keep their prefix platform and sit at no site" do
      assert Catalog.fleet_platform("macos-26-5") == :macos
      assert Catalog.fleet_site("macos-26-5") == nil
      assert Catalog.fleet_site(nil) == nil
    end

    test "a site pool passes the cluster network gate like its platform" do
      stub(Tuist.Environment, :runners_cluster_network_platforms, fn -> [:linux, :macos] end)

      assert Catalog.fleet_on_cluster_network?("tuist-runner-pool-ber1")
    end
  end

  # The catalog ships more than one macOS shape (see
  # `config/config.exs`); the tests above assert on whichever entry is
  # not the default rather than pinning a specific one.
  defp non_default_macos_shape do
    shape = Enum.find(Catalog.shapes(:macos), &(not &1.default?))

    refute is_nil(shape), "the macOS shape catalog needs a non-default shape for this test"

    shape
  end

  defp stub_xcode_versions(versions) do
    stub(Tuist.Environment, :runner_macos_xcode_versions, fn ->
      Enum.map(versions, &%{xcode_version: &1})
    end)
  end

  defp xcode_version_names do
    Enum.map(Catalog.xcode_versions(), & &1.xcode_version)
  end
end
