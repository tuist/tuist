defmodule Tuist.OnceEvents.DependencyFreshness do
  @moduledoc "Stable releases available when a build started."
  alias Tuist.ReleaseIndex

  @systems %{"npm" => "npm", "crates.io" => "cargo", "Go" => "go", "Maven" => "maven", "Hex" => "hex"}

  def package_key(dependency) do
    with {system, _} = key when is_binary(system) <- package(dependency),
         {:ok, _} <- stable(dependency.version, system) do
      key
    else
      _ -> nil
    end
  end

  def history(nil, _), do: {:ok, %{}}
  def history({system, name}, started_at), do: ReleaseIndex.lookup(system, name, started_at)

  # Native identities are only safe for local mirrors. External requests require
  # the resolver's explicit public coordinate, never an inferred package name.
  defp package(%{namespace: "swift", name: name, source_id: source_id}),
    do: {"swiftpm", ReleaseIndex.swift_source(name, source_id)}

  defp package(%{revision: revision}) when revision not in [nil, ""], do: nil
  defp package(%{namespace: "bazel", name: name}), do: {"bazel", name}

  defp package(%{version: v, osv: %{"ecosystem" => ecosystem, "name" => name, "version" => v}}),
    do: {@systems[ecosystem], name}

  defp package(_), do: nil

  def compare(version, versions, started_at, system \\ nil)
  def compare(_, versions, started_at, _) when map_size(versions) == 0 or is_nil(started_at), do: {nil, "unknown"}

  def compare(version, versions, started_at, system) when is_binary(version) do
    case stable(version, system) do
      {:ok, resolved} -> compare(resolved, versions, started_at, system)
      :error -> {nil, "unknown"}
    end
  end

  def compare(resolved, versions, started_at, system) do
    cutoff = DateTime.to_unix(started_at)
    available = for {raw, date} <- versions, date <= cutoff, {:ok, version} <- [stable(raw, system)], do: {version, raw}

    if Enum.any?(available, fn {v, _} -> Version.compare(v, resolved) == :eq end) do
      {latest, raw} = Enum.max_by(available, &elem(&1, 0), Version)

      kind =
        cond do
          latest.major > resolved.major -> "major"
          latest.minor > resolved.minor -> "minor"
          latest.patch > resolved.patch -> "patch"
          true -> "current"
        end

      {raw, kind}
    else
      {nil, "unknown"}
    end
  end

  defp stable(nil, _), do: :error

  defp stable(version, "bazel") do
    case String.split(version, ".") do
      [major] -> stable(major <> ".0.0", nil)
      [major, minor] -> stable(major <> "." <> minor <> ".0", nil)
      _ -> stable(version, nil)
    end
  end

  defp stable(version, _) do
    case Version.parse(String.replace_prefix(version, "v", "")) do
      {:ok, %Version{pre: []}} = result -> result
      _ -> :error
    end
  end
end
