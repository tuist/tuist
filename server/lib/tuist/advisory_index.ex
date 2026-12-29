defmodule Tuist.AdvisoryIndex do
  @moduledoc "Shared storage for completed public reports. Never stores project or build identifiers."
  import Ecto.Query

  alias Tuist.Repo

  def key(ecosystem, name, version), do: :crypto.hash(:sha256, [ecosystem, 0, name, 0, version])

  def store(%{"ecosystem" => ecosystem, "name" => name, "version" => version}, advisories, now)
      when ecosystem in ["Hex", "Maven", "crates.io", "npm", "Go"] do
    key = key(ecosystem, name, version)

    Repo.insert_all("public_advisory_cache", [%{key: key, advisories: advisories, checked_at: now}],
      conflict_target: :key,
      on_conflict:
        from(c in "public_advisory_cache",
          where: c.checked_at < ^now,
          update: [set: [advisories: ^advisories, checked_at: ^now]]
        )
    )
  end

  def store(_, _, _), do: :ok

  def fetch([]), do: %{}

  def fetch(keys) do
    # Don't report an old empty result as a clean check.
    cutoff = DateTime.add(DateTime.utc_now(), -24, :hour)

    Map.new(
      Repo.all(
        from c in "public_advisory_cache",
          where: c.key in ^keys,
          where: c.checked_at >= ^cutoff or fragment("cardinality(?) > 0", c.advisories),
          select: {c.key, c.advisories}
      )
    )
  end
end
