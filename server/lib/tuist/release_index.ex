defmodule Tuist.ReleaseIndex do
  @moduledoc "Public release histories shared across projects. Version dates are UTC Unix seconds."
  import Ecto.Query

  alias Tuist.Leases
  alias Tuist.ReleaseIndex.Hex
  alias Tuist.ReleaseIndex.HTTP
  alias Tuist.Repo
  alias TuistCommon.Registry.Swift.KeyNormalizer

  @packages "package_release_index"
  @feeds "release_feeds"
  @day 86_400

  def snapshot(provider) do
    Repo.one(from f in @feeds, where: f.provider == ^provider, select: f.cursor)
  end

  def publish(provider, rows, cursor) do
    now = DateTime.utc_now(:second)

    {:ok, _} =
      Repo.transaction(fn ->
        rows
        |> Enum.map(fn {name, versions} -> entry(provider, name, versions, now, nil) end)
        |> Enum.chunk_every(500)
        |> Enum.each(&store/1)

        checkpoint(provider, cursor, now)
      end)

    :ok
  end

  def invalidate_hex(names, cursor) do
    now = DateTime.utc_now(:second)

    {:ok, _} =
      Repo.transaction(fn ->
        # Take the feed row lock before package locks, in the same order as refreshes.
        checkpoint("hex", cursor, now)
        # Only packages previously requested by a build need a release history.
        Repo.update_all(from(p in @packages, where: p.ecosystem == "hex" and p.name in ^names), set: [refresh_at: now])
      end)

    :ok
  end

  def checked(provider) do
    Repo.update_all(from(f in @feeds, where: f.provider == ^provider), set: [checked_at: DateTime.utc_now(:second)])
    :ok
  end

  defp checkpoint(provider, cursor, now) do
    Repo.insert_all(@feeds, [%{provider: provider, cursor: cursor, checked_at: now}],
      conflict_target: :provider,
      on_conflict: {:replace, [:cursor, :checked_at]}
    )
  end

  # The GitHub tags endpoint gives us no publication time. Never backdate a
  # version to its source commit: a tag may have been created much later.
  def observe_swift(name, versions, observed_at, pins \\ []) do
    dates = Map.new(versions, &{&1, observed_at})

    Repo.query!(
      """
      INSERT INTO package_release_index AS p (ecosystem, name, versions, checked_at, swift_sources)
      VALUES ('swiftpm', $1, $2, to_timestamp($3), $4)
      ON CONFLICT (ecosystem, name) DO UPDATE SET
        versions = (SELECT coalesce(jsonb_object_agg(v.key, least(p.versions->v.key, excluded.versions->v.key)), '{}'::jsonb)
                    FROM jsonb_object_keys(CASE WHEN p.checked_at > excluded.checked_at
                      THEN p.versions ELSE excluded.versions END) AS v(key)),
        checked_at = greatest(p.checked_at, excluded.checked_at),
        swift_sources = CASE WHEN p.checked_at > excluded.checked_at THEN p.swift_sources ELSE excluded.swift_sources END
      """,
      [String.downcase(name), dates, observed_at, swift_sources(name, pins)]
    )

    :ok
  end

  # Struo hashes the source separately from the identity. Registry packages
  # share an endpoint, and GitHub forks often share the same basename.
  defp swift_sources(handle, pins) do
    [owner, repo] = String.split(handle, "/")
    {scope, package} = KeyNormalizer.normalize_scope_name(owner, repo)

    github =
      for path <- [handle, String.downcase(handle)],
          kind <- ["source", "remoteSourceControl"],
          suffix <- ["", ".git"],
          uniq: true do
        {String.downcase(repo), "#{kind}:https://github.com/#{path}#{suffix}"}
      end

    registry = {"#{scope}.#{package}", "registry:https://tuist.dev/api/registry/swift"}

    aliases =
      for {identity, source} <- [registry | github], do: identity <> :crypto.hash(:sha256, "swift.source.v1\n" <> source)

    revisions = for [version, sha] <- pins, sha != "", do: swift_pin(repo, version, sha)
    [swift_pin(elem(registry, 0), "", "") | revisions ++ aliases]
  end

  def swift_pin(identity, _version, ""), do: "registry:" <> String.downcase(identity)

  def swift_pin(identity, version, revision) do
    :crypto.hash(:sha256, ["pin:", String.downcase(identity), 0, version, 0, String.downcase(revision)])
  end

  # A missing key needs a package fetch. Native snapshots only consume covered local results.
  def local(_, requests) when map_size(requests) == 0, do: %{}

  def local("swiftpm", requests) do
    keys = Map.keys(requests)

    matches =
      Repo.all(
        from p in @packages,
          where: not is_nil(p.swift_sources) and fragment("? && ?::bytea[]", p.swift_sources, ^keys),
          select: {p.swift_sources, p.versions, p.checked_at}
      )

    for {sources, versions, checked} <- matches, key <- Enum.uniq(sources), Map.has_key?(requests, key), reduce: %{} do
      acc -> Map.update(acc, key, feed_result(versions, checked, requests[key], 600), fn _ -> {:ok, %{}} end)
    end
  end

  def local(system, requests) do
    feed = if system in ["hex", "bazel"], do: feed_time(system)
    names = Map.keys(requests)

    rows =
      from(p in @packages,
        where: p.ecosystem == ^system and p.name in ^names,
        select: {p.name, {p.versions, p.refresh_at, p.checked_at}}
      )
      |> Repo.all()
      |> Map.new()

    now = DateTime.utc_now()

    for {name, started} <- requests,
        {versions, expires, checked} = Map.get(rows, name, {%{}, nil, nil}),
        available?(system, checked, expires, now),
        into: %{} do
      result =
        case system do
          "bazel" -> feed_result(versions, feed, started, 1800)
          "hex" -> feed_result(versions, feed, started, 900)
          _ -> result(versions, checked, started, expires || DateTime.add(now, 60))
        end

      {name, result}
    end
  end

  defp available?("bazel", _, _, _), do: true
  defp available?(_, nil, _, _), do: false
  defp available?(_, _, expires, now), do: is_nil(expires) or DateTime.after?(expires, now)

  def swift_source(identity, source_id), do: String.downcase(identity) <> source_id

  def lookup("swiftpm", {identity, source_id}, started_at) do
    lookup("swiftpm", swift_source(identity, source_id), started_at)
  end

  def lookup(system, name, started_at) do
    Map.get_lazy(local(system, %{name => started_at}), name, fn -> refresh_missing(system, name, started_at) end)
  end

  def refresh_missing("swiftpm", _, _), do: {:ok, %{}}

  def refresh_missing(system, name, started_at) when system in ~w(hex npm cargo go maven) do
    feed = if system == "hex", do: feed_time(system)

    case refresh(system, name) do
      {:ok, versions, _, _} when system == "hex" -> feed_result(versions, feed, started_at, 900)
      {:ok, versions, expires, checked} -> result(versions, checked, started_at, expires)
      {:stale, _} = stale -> stale
      _ -> {:stale, %{}}
    end
  end

  defp feed_time(provider) do
    Repo.one(from f in @feeds, where: f.provider == ^provider, select: f.checked_at)
  end

  defp feed_result(versions, nil, _, _), do: {:stale, versions}

  defp feed_result(versions, checked_at, started_at, interval) do
    result(versions, checked_at, started_at, DateTime.add(DateTime.utc_now(:second), interval))
  end

  # A valid cache hit may not yet include every release available at build time.
  defp result(versions, checked_at, started_at, retry_at) do
    if DateTime.before?(checked_at, started_at),
      do: {{:retry_at, DateTime.truncate(retry_at, :second)}, versions},
      else: {:ok, versions}
  end

  defp read(ecosystem, name) do
    Repo.one(
      from p in @packages,
        where: p.ecosystem == ^ecosystem and p.name == ^name,
        select: {p.versions, p.refresh_at, p.checked_at}
    )
  end

  defp refresh(ecosystem, name) do
    key = "releases:#{ecosystem}:#{name}"

    refresh = fn holder ->
      now = DateTime.utc_now(:second)

      {versions, refresh_at, checked_at} = read(ecosystem, name) || {%{}, nil, nil}

      if refresh_at && DateTime.after?(refresh_at, now) do
        {:ok, versions, refresh_at, checked_at}
      else
        case fetch_and_store(ecosystem, name, key, holder, now) do
          {:ok, _, _, _} = result -> result
          _ -> {:stale, versions}
        end
      end
    end

    Leases.with_lease(key, refresh, wait: 1000)
  end

  defp fetch_and_store(ecosystem, name, key, holder, now) do
    generation = if ecosystem == "hex", do: hex_generation(false)

    with {:ok, versions} <- fetch(ecosystem, name),
         true <- Leases.held?(key, holder) do
      ttl = if map_size(versions) == 0, do: 3600, else: @day
      refresh_at = DateTime.add(now, ttl)

      {:ok, result} =
        Repo.transaction(fn ->
          if ecosystem != "hex" or (not is_nil(generation) and generation == hex_generation(true)) do
            store([entry(ecosystem, name, versions, now, refresh_at)])
            {:ok, versions, refresh_at, now}
          else
            :invalidated
          end
        end)

      result
    end
  end

  defp hex_generation(lock?) do
    query = from f in @feeds, where: f.provider == "hex", select: fragment("md5(?)", f.cursor)
    Repo.one(if lock?, do: lock(query, "FOR SHARE"), else: query)
  end

  defp entry(ecosystem, name, versions, now, refresh_at) do
    %{ecosystem: ecosystem, name: name, versions: versions, checked_at: now, refresh_at: refresh_at}
  end

  defp store(rows) do
    Repo.insert_all(@packages, rows,
      conflict_target: [:ecosystem, :name],
      on_conflict: {:replace, [:versions, :checked_at, :refresh_at]}
    )
  end

  defp fetch("hex", name) do
    case Hex.releases(name) do
      {:error, :not_found} ->
        checked_at = feed_time("hex")
        if checked_at && DateTime.diff(DateTime.utc_now(), checked_at) <= 1800, do: {:ok, %{}}, else: {:error, :pending}

      other ->
        other
    end
  end

  defp fetch(system, name) do
    url = "https://api.deps.dev/v3/systems/#{system}/packages/#{URI.encode(name, &URI.char_unreserved?/1)}"

    with {:ok, %{status: 200, body: body}} <- HTTP.get(url),
         {:ok, %{"versions" => versions}} when is_list(versions) <- JSON.decode(body) do
      dates =
        for %{"versionKey" => %{"version" => version}, "publishedAt" => date} <- versions,
            is_binary(version) and is_binary(date),
            {:ok, time, _} <- [DateTime.from_iso8601(date)],
            into: %{},
            do: {version, DateTime.to_unix(time)}

      {:ok, dates}
    else
      {:error, reason} when reason in [:not_found, :invalid_package] -> {:ok, %{}}
      _ -> {:error, :unavailable}
    end
  end
end
