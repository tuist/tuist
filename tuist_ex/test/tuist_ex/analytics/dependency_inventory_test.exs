defmodule TuistEx.Analytics.DependencyInventoryTest do
  use ExUnit.Case, async: true

  alias TuistEx.Analytics.DependencyInventory

  test "only distinct locked packages and Git identities, never paths or URLs" do
    git = %Mix.Dep{
      scm: Mix.SCM.Git,
      app: :custom,
      opts: [lock: {:git, "https://private.example/package", "abc123", []}]
    }

    deps = [
      hex(:ecto),
      hex(:ecto),
      git,
      %{hex(:old) | scm: Mix.SCM.Path},
      hex("/private/path"),
      hex("https://private.example/package"),
      hex(<<255>>),
      hex(""),
      hex(String.duplicate("x", 513))
    ]

    assert DependencyInventory.snapshot(deps, "mix:dev:host") == %{
             version: 1,
             scope: "mix:dev:host",
             dependencies: [
               %{namespace: "hex.other", name: "ecto", version: "1.2"},
               %{namespace: "git", name: "custom", version: "", revision: "abc123"}
             ]
           }
  end

  test "distinguishes alternate Hex repositories without sending their names" do
    deps =
      for repo <- ["hexpm", "hexpm:private"],
          do: %{hex(:ecto) | opts: [lock: {:hex, :ecto, "1.2", nil, [], [], repo}]}

    assert [%{namespace: "hex.public"}, %{namespace: "hex.other"}] =
             DependencyInventory.snapshot(deps, "mix:dev:host").dependencies
  end

  test "bounds both the distinct count and the entire encoded request" do
    deps = Enum.map(1..5001, &hex("package#{&1}"))
    assert length(DependencyInventory.snapshot(deps, "mix:dev:host").dependencies) == 5000

    large = Enum.map(1..5000, &hex(String.pad_leading(to_string(&1), 512, "x")))
    body = DependencyInventory.snapshot(large, "mix:dev:host")
    assert byte_size(JSON.encode!(body)) in (1_048_576 - 570)..1_048_576
  end

  defp hex(name), do: %Mix.Dep{scm: Hex.SCM, app: :alias, opts: [lock: {:hex, name, "1.2"}]}
end
