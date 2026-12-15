defmodule Tuist.Sandboxes.XcodeTest do
  use ExUnit.Case, async: true
  use Mimic

  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Xcode

  # 26.6 has an image of its own, on macOS 26, and is in a macOS 26 bundle.
  # 27.2 is in a bundle on each release, 27.0 only in macOS 26's.
  setup do
    stub(Tuist.Environment, :macos_sandbox_xcode_versions, fn -> ["26.6"] end)

    stub(Tuist.Environment, :macos_sandbox_bundles, fn ->
      [
        %{name: "bundle-27", os_version: "macos-26", xcode_versions: ["27.0", "27.2"]},
        %{name: "bundle-27-macos-27", os_version: "macos-27", xcode_versions: ["27.2"]},
        %{name: "bundle-26", os_version: "macos-26", xcode_versions: ["26.5", "26.6"]}
      ]
    end)

    ready(["macos", "macos-xcode-26-6", "macos-bundle-27-xcode-27-2", "macos-bundle-27-macos-27-xcode-27-2"])
    :ok
  end

  defp ready(templates) do
    stub(Nodes, :connected_nodes, fn ->
      [%{name: "mac-a", platform: "darwin", templates: Enum.map(templates, &%{name: &1, ready: true})}]
    end)
  end

  test "the served macOS releases list the Xcodes each one runs, the default Xcode's release first" do
    assert Xcode.os_versions() == [
             %{os_version: "macos-26", xcode_versions: ["26.6", "27.0", "27.2", "26.5"]},
             %{os_version: "macos-27", xcode_versions: ["27.2"]}
           ]

    stub(Tuist.Environment, :macos_sandbox_xcode_versions, fn -> [] end)
    assert Xcode.os_versions() == []
  end

  test "an Xcode served on two releases boots the image of the release asked for" do
    template = Xcode.template("27.2")
    assert Xcode.template_for(nil, template, "macos-27") == {:ok, "macos-bundle-27-macos-27-xcode-27-2"}
    assert Xcode.template_for(nil, template, "macos-26") == {:ok, "macos-bundle-27-xcode-27-2"}
    # Without a release it keeps the image it booted before the choice existed.
    assert Xcode.template_for(nil, template, nil) == {:ok, "macos-bundle-27-xcode-27-2"}
  end

  test "a pair no image holds is refused with the Xcode and the release" do
    assert Xcode.template_for(nil, Xcode.template("27.0"), "macos-27") ==
             {:error, {:unserved_macos_version, "27.0", "macos-27"}}

    # The default Xcode runs on its own release only.
    assert Xcode.template_for(nil, "macos", "macos-27") == {:error, {:unserved_macos_version, "26.6", "macos-27"}}
    assert Xcode.template_for(nil, "macos", "macos-28") == {:error, {:unserved_macos_version, "26.6", "macos-28"}}
    assert Xcode.template_for(nil, "macos-xcode-15-4", "macos-26") == {:error, {:unserved_macos_version, nil, "macos-26"}}
  end

  test "the default template stays on its release, where its warm Macs are" do
    ready(["macos", "macos-bundle-26-xcode-26-6"])
    assert Xcode.template_for(nil, "macos", "macos-26") == {:ok, "macos"}
  end

  test "an Xcode with an image of its own moves to a bundle of the release only once a host has it ready" do
    assert Xcode.template_for(nil, "macos-xcode-26-6", "macos-26") == {:ok, "macos-xcode-26-6"}
    ready(["macos", "macos-xcode-26-6", "macos-bundle-26-xcode-26-6"])
    assert Xcode.template_for(nil, "macos-xcode-26-6", "macos-26") == {:ok, "macos-bundle-26-xcode-26-6"}
  end

  test "a bundle no host has prepared yet is still the release's image when nothing else serves the pair" do
    ready(["macos"])
    assert Xcode.template_for(nil, Xcode.template("27.2"), "macos-27") == {:ok, "macos-bundle-27-macos-27-xcode-27-2"}
  end

  test "a bundle's template is kept on its own release and refused on another" do
    assert Xcode.template_for(nil, "macos-bundle-27-macos-27-xcode-27-2", "macos-27") ==
             {:ok, "macos-bundle-27-macos-27-xcode-27-2"}

    assert Xcode.template_for(nil, "macos-bundle-27-macos-27-xcode-27-2", "macos-26") ==
             {:error, {:unserved_macos_version, nil, "macos-26"}}
  end

  describe "with the runner catalog's default on macOS 27" do
    # Production's catalog: Xcode 27.2 on macOS 27 is the default, which
    # bundle-27-macos-27 serves and the `macos` template boots.
    setup do
      stub(Tuist.Runners.Catalog, :default_macos_os_version, fn -> %{os_version: "macos-27"} end)
      stub(Tuist.Environment, :macos_sandbox_xcode_versions, fn -> ["27.2"] end)
      :ok
    end

    test "the default release lists first, and the template boots its bundle" do
      assert [%{os_version: "macos-27", xcode_versions: ["27.2"]}, %{os_version: "macos-26"}] = Xcode.os_versions()
      assert Xcode.default_bundle() == "bundle-27-macos-27"
    end

    test "a create without a release runs on the default one when it serves the Xcode" do
      assert Xcode.template_for(nil, "macos", nil) == {:ok, "macos"}

      assert Xcode.template_for(nil, Xcode.template("27.2"), nil) ==
               {:ok, "macos-bundle-27-macos-27-xcode-27-2"}

      # 26.6 runs only on macOS 26, so it keeps its Tahoe template.
      assert Xcode.template_for(nil, Xcode.template("26.6"), nil) == {:ok, "macos-xcode-26-6"}
    end

    test "the default Xcode on macOS 26 boots a Tahoe image, never the macOS 27 default template" do
      assert Xcode.template_for(nil, "macos", "macos-26") == {:ok, "macos-bundle-27-xcode-27-2"}
      ready(["macos"])
      assert Xcode.template_for(nil, "macos", "macos-26") == {:ok, "macos-xcode-27-2"}
    end
  end
end
