defmodule Tuist.Dependencies.Health do
  @moduledoc "Local release comparisons and existing public advisory evidence for native build snapshots."
  alias Tuist.AdvisoryIndex
  alias Tuist.Dependencies
  alias Tuist.OnceEvents.DependencyFreshness
  alias Tuist.ReleaseIndex

  @systems %{
    "xcode" => {"swiftpm", "swiftpm", nil},
    "bazel" => {"bzlmod.public", "bazel", nil},
    "mix" => {"hex.public", "hex", "Hex"},
    "gradle" => {"maven.public", "maven", "Maven"},
    "cargo" => {"cargo.public", "cargo", "crates.io"}
  }

  def snapshot(project_id, system, id, started_at) do
    case Dependencies.snapshot(project_id, system, id) do
      nil ->
        nil

      %{"dependencies" => packages} ->
        rows = compare(packages, Map.fetch!(@systems, system), started_at)
        %{summary: summary(rows), rows: rows}
    end
  end

  defp compare(packages, {namespace, index, ecosystem}, started_at) do
    entries =
      for package <- packages do
        key = package_key(namespace, package)

        {package, key, advisory_key(ecosystem, key, package["version"])}
      end

    requests = for {_, key, _} <- entries, key, started_at, into: %{}, do: {key, started_at}
    histories = ReleaseIndex.local(index, requests)
    evidence = AdvisoryIndex.fetch(for {_, _, key} <- entries, key, uniq: true, do: key)

    for {package, key, advisory_key} <- entries do
      {latest, kind} =
        case histories[key] do
          {:ok, versions} -> DependencyFreshness.compare(package["version"], versions, started_at, index)
          _ -> {nil, "unknown"}
        end

      %{
        namespace: hd(String.split(package["namespace"], ":", parts: 2)),
        name: package["name"],
        version: package["version"],
        revision: package["revision"],
        latest_version: latest,
        update_kind: kind,
        scanned: Map.has_key?(evidence, advisory_key),
        advisories: Map.get(evidence, advisory_key, [])
      }
    end
  end

  defp advisory_key(ecosystem, key, version) do
    if key && ecosystem && version != "", do: AdvisoryIndex.key(ecosystem, key, version)
  end

  defp package_key("swiftpm", %{"namespace" => "swiftpm.github:" <> hash, "name" => name}) do
    case Base.decode16(hash, case: :lower) do
      {:ok, source} when byte_size(source) == 32 -> ReleaseIndex.swift_source(name, source)
      _ -> nil
    end
  end

  defp package_key(namespace, %{"namespace" => other}) when namespace != other, do: nil

  defp package_key("swiftpm", package),
    do: ReleaseIndex.swift_pin(package["name"], package["version"], package["revision"])

  # A Cargo Git checkout can share a name and version with a registry release.
  defp package_key(_, %{"revision" => revision}) when revision != "", do: nil

  defp package_key("maven.public", %{"name" => name}) do
    if Regex.match?(~r/\A[\p{L}\p{N}._+-]+:[\p{L}\p{N}._+-]+\z/u, name), do: name
  end

  defp package_key(_, package), do: package["name"]

  defp summary(rows) do
    counts = Enum.frequencies_by(rows, & &1.update_kind)

    %{
      total: length(rows),
      checked: length(rows) - Map.get(counts, "unknown", 0),
      major: Map.get(counts, "major", 0),
      minor: Map.get(counts, "minor", 0),
      patch: Map.get(counts, "patch", 0),
      affected: Enum.count(rows, &(&1.advisories != [])),
      scanned: Enum.count(rows, & &1.scanned)
    }
  end
end
