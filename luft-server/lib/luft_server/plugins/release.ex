defmodule LuftServer.Plugins.Release do
  @moduledoc """
  Checks a plugin version an agent wrote, and publishes it once a person agrees.

  A version is `%{"app" => contract, "logic" => lua, "tests" => lua}` with an
  optional `"screen"` (TSX) and `"migration"` (Lua). Checking runs its tests on
  made-up records, builds its screen and rehearses the change on the real
  records, all without writing. Publishing repeats the rehearsal on what the
  branch holds then, and commits the code and every converted record at once, so
  people see the old version with old records or the new one with new records.
  """

  alias LuftServer.Git
  alias LuftServer.Plugins.App
  alias LuftServer.Plugins.Logic
  alias LuftServer.Plugins.Records
  alias LuftServer.Threads.Cards

  @parts ~w(app logic screen migration tests)
  @batch 100
  # Enroute takes 32 MiB per commit.
  @max_commit_bytes 24 * 1024 * 1024
  @attempts 5

  def branch(id), do: "refs/heads/plugins/#{id}"

  @doc "The live version's own files, so an agent can edit them, or `:not_found`."
  def source(scope, id) do
    Git.session(scope.organization_id, fn git ->
      with {:ok, {_, files}} <- Git.branch(git, branch(id)),
           {:ok, live} <- live(git, files),
           {:ok, logic} <- text(git, files, "logic.lua"),
           {:ok, tests} <- text(git, files, "tests.lua"),
           {:ok, screen} <- text(git, files, "screen.tsx") do
        {:ok,
         %{
           "version" => live["version"],
           "app" => App.author(live["app"]),
           "logic" => logic,
           "tests" => tests,
           "screen" => screen
         }}
      else
        {:ok, nil} -> {:error, :not_found}
        error -> error
      end
    end)
  end

  @doc """
  Everything wrong with the version, or `{:ok, plan}`: the version it would
  replace, its built screen, and what publishing does to stored records.
  """
  def check(scope, id, version) do
    with {:ok, version} <- shape(version),
         :ok <- actions(version),
         :ok <- tests(version),
         {:ok, bundle} <- screen(version),
         {:ok, change} <-
           Git.session(scope.organization_id, fn git ->
             with {:ok, _head, _files, live} <- current(git, id),
                  {:ok, records, effects} <- convert(git, live, version),
                  draft = %{approved_by: 0, request_id: Ecto.UUID.generate(), bundle: bundle},
                  :ok <- fits(Map.merge(records, code(%{}, version, draft, 1, scope))),
                  do:
                    {:ok,
                     Map.merge(effects, %{base: live["version"], base_id: live["request_id"]})}
           end) do
      {:ok, Map.put(change, :bundle, bundle)}
    end
  end

  @doc """
  Publishes a version a person agreed to, if `plan.base` is still the live one.
  Repeating a `plan.request_id` answers the version it already published.
  """
  def publish(scope, id, version, plan) do
    with {:ok, version} <- shape(version),
         :ok <- actions(version),
         :ok <- tests(version),
         {:ok, bundle} <- screen(version) do
      plan = Map.put(plan, :bundle, bundle)

      Git.session(
        scope.organization_id,
        &attempt(&1, scope, id, version, plan, @attempts)
      )
    end
  end

  # Someone using the plugin moves its branch, so read, convert and try again.
  defp attempt(git, scope, id, version, plan, left) do
    with {:ok, head, files, live} <- current(git, id),
         false <- live["request_id"] == plan.request_id && {:ok, live["version"]},
         :ok <- same_base(live, plan),
         {:ok, records, effects} <- convert(git, live, version),
         :ok <- same_loss(effects, plan),
         number = (plan.base || 0) + 1,
         changes =
           Map.merge(records, code(files, version, plan, number, scope)),
         :ok <- fits(changes) do
      case Git.commit_on(git, scope, branch(id), head, "Publish version #{number}", changes) do
        :ok ->
          {:ok, number}

        {:error, :revision_conflict} when left > 1 ->
          attempt(git, scope, id, version, plan, left - 1)

        error ->
          error
      end
    end
  end

  @doc "Moves the plugin's branch aside. Restoring it is a rename back."
  def archive(git, id) do
    case Git.branch(git, branch(id)) do
      {:ok, nil} ->
        :ok

      {:ok, {head, _}} ->
        Git.rename(
          git,
          branch(id),
          head,
          "refs/heads/deleted-plugins/#{id}/#{String.slice(head.hex, 0, 12)}"
        )

      error ->
        error
    end
  end

  @doc """
  What deleting the plugin would take away: its live version's `request_id` and
  how many records it holds, or nil when nothing was ever published.
  """
  def held(scope, id) do
    Git.session(scope.organization_id, fn git ->
      with {:ok, _head, files, live} <- current(git, id) do
        records = files |> ids() |> Enum.sum_by(fn {_, ids} -> MapSet.size(ids) end)
        {:ok, live["version"] && %{base_id: live["request_id"], records: records}}
      end
    end)
  end

  @doc "The live contract and version from a branch's files."
  def live(git, files) do
    with {:ok, bytes} when is_binary(bytes) <- text(git, files, "app.json"),
         {:ok, live} <- Jason.decode(bytes) do
      {:ok, live}
    else
      {:ok, nil} -> {:error, :not_found}
      {:error, %Jason.DecodeError{}} -> {:error, :damaged_plugin}
      error -> error
    end
  end

  def text(git, files, path) do
    if object = files[path], do: Git.object(git, object), else: {:ok, nil}
  end

  defp current(git, id) do
    case Git.branch(git, branch(id)) do
      {:ok, nil} ->
        {:ok, nil, %{},
         %{"version" => nil, "app" => %{"collections" => %{}, "actions" => %{}}, "files" => %{}}}

      {:ok, {head, files}} ->
        with {:ok, live} <- live(git, files),
             do: {:ok, head, files, Map.put(live, "files", files)}

      error ->
        error
    end
  end

  defp same_base(live, plan) do
    # Numbers start over when a plugin is deleted and its id used again.
    if live["version"] == plan.base and live["request_id"] == plan.base_id,
      do: :ok,
      else:
        {:error,
         "Someone published another version meanwhile. Read the plugin again and redo the change."}
  end

  # A person agreed to lose these and no others.
  defp same_loss(effects, plan) do
    if effects.removed == plan.removed,
      do: :ok,
      else:
        {:error,
         "The plugin's records changed while this waited, so it would now remove different data. Ask again."}
  end

  defp shape(version) when is_map(version) do
    version = Map.reject(version, fn {_, value} -> is_nil(value) end)

    with [] <- Map.keys(version) -- @parts,
         {:ok, app} <- App.validate(version["app"]),
         # Without actions there is no logic to write or test.
         version =
           if(app["actions"] == %{},
             do: Map.merge(%{"logic" => "", "tests" => ""}, version),
             else: version
           ),
         :ok <- texts(version) do
      {:ok, %{version | "app" => app}}
    else
      [part | _] -> {:error, "A version has no part called #{part}."}
      error -> error
    end
  end

  defp shape(_), do: {:error, "Give the version's app, logic and tests."}

  defp texts(version) do
    limit = Logic.limits()["source_bytes"]

    Enum.find_value(~w(logic tests screen migration), :ok, fn part ->
      text = version[part]
      optional = is_nil(text) and part in ~w(screen migration)

      if not optional and
           not (is_binary(text) and String.valid?(text) and byte_size(text) <= limit),
         do: {:error, "Give #{part} as text of up to #{limit} bytes."}
    end)
  end

  defp actions(version) do
    declared = version["app"]["actions"] |> Map.keys() |> Enum.sort()

    with {:ok, written, _} <-
           Logic.names(
             [{"logic.lua", version["logic"]}],
             "actions",
             empty(version["app"]),
             context()
           ) do
      case {declared -- written, written -- declared} do
        {[], []} ->
          :ok

        {[name | _], _} ->
          {:error, "The app offers #{name}, but the logic has no actions.#{name}."}

        {_, [name | _]} ->
          {:error, "The logic has actions.#{name}, but the app doesn't offer it."}
      end
    end
  end

  # Each test starts with no records and calls `actions.x{...}` itself.
  defp tests(version) do
    sources = [{"logic.lua", version["logic"]}, {"tests.lua", version["tests"]}]
    records = empty(version["app"])

    with {:ok, names, _} <- Logic.names(sources, "tests", records, context()),
         :ok <- enough(names, version["app"]["actions"]) do
      Enum.reduce_while(Enum.sort(names), :ok, fn name, :ok ->
        case Logic.call(sources, ["tests", name], [], records, context()) do
          {:ok, _, _} ->
            {:cont, :ok}

          {:error, message} when is_binary(message) ->
            {:halt, {:error, "Test #{name} failed: #{message}"}}

          error ->
            {:halt, error}
        end
      end)
    end
  end

  defp enough([], actions) when actions != %{},
    do: {:error, "Write at least one test, as function tests.name(), that calls the actions."}

  defp enough(names, _) when length(names) > 50, do: {:error, "Write at most 50 tests."}
  defp enough(_, _), do: :ok

  defp screen(%{"screen" => tsx, "app" => app}), do: Cards.build_screen(tsx, app)
  defp screen(_), do: {:ok, nil}

  defp empty(app) do
    %Records{
      app: app,
      files: %{},
      read: &{:error, &1},
      request_id: Ecto.UUID.generate(),
      now: context().now
    }
  end

  defp context(user_id \\ 0),
    do: %{user_id: user_id, now: DateTime.utc_now(:second) |> DateTime.to_iso8601()}

  # Answers the record files to write and `%{changed: n, removed: [{title, n}]}`.
  # Reads one collection at a time, and only those this version changes, so how
  # much a plugin holds in all never stops it from getting a new version.
  defp convert(git, live, version) do
    old = live["app"]["collections"]
    new = version["app"]["collections"]
    ids = ids(live["files"])

    with :ok <- renames(old, new),
         {:ok, functions} <- migrations(version, new) do
      old
      |> Map.keys()
      |> Enum.reduce_while({:ok, %{}, %{changed: 0, removed: []}}, fn name, {:ok, all, sum} ->
        git |> change(live, version, name, ids, functions) |> add(all, sum)
      end)
    end
  end

  defp add({:ok, written, gone, removed}, all, sum) do
    all = all |> Map.merge(written) |> Map.merge(gone)

    effects = %{
      changed: sum.changed + map_size(written),
      removed: Enum.sort(removed ++ sum.removed)
    }

    case fits(all) do
      :ok -> {:cont, {:ok, all, effects}}
      error -> {:halt, error}
    end
  end

  defp add(error, _all, _sum), do: {:halt, error}

  # One collection's files to write, those to delete, and what that takes away.
  defp change(git, live, version, name, ids, functions) do
    old = live["app"]["collections"][name]
    new = version["app"]["collections"][name]
    held = Map.get(ids, name, MapSet.new())

    cond do
      MapSet.size(held) == 0 ->
        {:ok, %{}, %{}, []}

      is_nil(new) ->
        gone = Map.new(held, &{Records.path(name, &1), :delete})
        {:ok, %{}, gone, [{old["title"], MapSet.size(held)}]}

      new["fields"] == old["fields"] and name not in functions ->
        {:ok, %{}, %{}, []}

      true ->
        store = %{empty(live["app"]) | files: live["files"], read: &Git.object(git, &1)}
        custom = if name in functions, do: migration(version)

        with {:ok, records, _} <- Records.all(store, name),
             batches = Enum.chunk_every(records, @batch),
             {:ok, pairs} <- batches(batches, name, {old, new}, custom, version["app"], []),
             :ok <- linked(name, pairs, new, ids),
             do: {:ok, written(name, pairs), %{}, removed(pairs, old, new)}
    end
  end

  defp ids(files) do
    for {path, _} <- files, ["data", name, file] <- [String.split(path, "/")], reduce: %{} do
      ids ->
        id = Path.rootname(file, ".json")
        Map.update(ids, name, MapSet.new([id]), &MapSet.put(&1, id))
    end
  end

  defp written(name, pairs) do
    for {before, record} <- pairs, before != record, into: %{} do
      record = %{record | "revision" => before["revision"] + 1, "updated_at" => context().now}
      {Records.path(name, record["id"]), Records.encode(record)}
    end
  end

  defp migration(version) do
    [
      {"migration.lua", version["migration"] || ""},
      {"batch.lua",
       "function tests.batch(name, all) local out = {} for i, r in ipairs(all) do out[i] = migrate[name](r) or r end return out end"}
    ]
  end

  defp migrations(version, new) do
    with {:ok, functions, _} <-
           Logic.names(migration(version), "migrate", empty(version["app"]), context()),
         :ok <- known(functions, new),
         do: {:ok, functions}
  end

  defp known(functions, new) do
    case Enum.reject(functions, &is_map_key(new, &1)) do
      [] ->
        :ok

      [name | _] ->
        {:error, "The migration converts #{name}, which isn't a collection in this version."}
    end
  end

  defp batches([], _name, _schemas, _custom, _app, done), do: {:ok, done}

  defp batches([batch | rest], name, {old, new} = schemas, custom, app, done) do
    moves = moves(old, new)
    renamed = Enum.map(batch, &rename(&1, moves))
    added = Map.drop(new["fields"], Map.keys(old["fields"]) ++ Map.values(moves))

    with {:ok, results} <- custom(custom, name, renamed, app),
         {:ok, pairs} <- valid(batch, results, name, {new, added}, is_nil(custom)),
         do: batches(rest, name, schemas, custom, app, pairs ++ done)
  end

  defp custom(nil, _name, records, _app), do: {:ok, records}

  defp custom(sources, name, records, app) do
    case Logic.call(
           sources,
           ["tests", "batch"],
           [name, records],
           empty(app),
           context(),
           8_000_000
         ) do
      {:ok, results, _} when is_list(results) and length(results) == length(records) ->
        {:ok, results}

      {:ok, _, _} ->
        {:error, "migrate.#{name} must return the record."}

      {:error, message} when is_binary(message) ->
        {:error, "migrate.#{name} failed: #{message}"}

      error ->
        error
    end
  end

  # Only fields this version adds get their default: an old one is empty because
  # someone cleared it.
  defp valid(batch, results, name, {schema, added}, automatic?) do
    defaults = for {field, %{"default" => value}} <- added, into: %{}, do: {field, value}
    largest = App.limits()["record_bytes"]

    batch
    |> Enum.zip(results)
    |> Enum.reduce_while({:ok, []}, fn {before, result}, {:ok, done} ->
      with true <- is_map(result),
           result = result |> Map.reject(fn {_, value} -> is_nil(value) end),
           result = defaults |> Map.merge(result) |> Map.take(Map.keys(schema["fields"])),
           {:ok, values} <- App.values(schema["fields"], result, defaults: false),
           record = before |> Map.take(~w(id revision created_at updated_at)) |> Map.merge(values),
           {:size, true} <- {:size, byte_size(Records.encode(record)) <= largest} do
        {:cont, {:ok, [{before, record} | done]}}
      else
        {:size, false} ->
          {:halt, {:error, "A record of #{name} would hold more than #{div(largest, 1024)} KB."}}

        false ->
          {:halt, {:error, "migrate.#{name} must return the record."}}

        {:error, problem} when automatic? ->
          {:halt,
           {:error,
            "Stored #{name} don't fit this version: #{problem} Write migrate.#{name} to convert them."}}

        {:error, problem} ->
          {:halt, {:error, "migrate.#{name} returned a record that doesn't fit: #{problem}"}}
      end
    end)
  end

  # The old value under its new name. A migration still sees removed fields.
  defp rename(record, moves) do
    for {was, name} <- moves, is_map_key(record, was), reduce: record do
      record -> record |> Map.put(name, record[was]) |> Map.delete(was)
    end
  end

  # What this version renames, as old name to new. `was` stays in the contract
  # after its rename, and the old name may be used again, so only a new field
  # whose old one goes away in this version counts.
  defp moves(old, new) do
    for {name, %{"was" => was}} <- new["fields"],
        is_map_key(old["fields"], was),
        not is_map_key(old["fields"], name),
        not is_map_key(new["fields"], was),
        into: %{},
        do: {was, name}
  end

  defp renames(old, new) do
    Enum.find_value(new, :ok, fn {collection, schema} ->
      before = old[collection]["fields"] || %{}

      renamed =
        for {name, %{"was" => was}} <- schema["fields"],
            not is_map_key(before, name),
            do: {name, was}

      Enum.find_value(renamed, fn {name, was} ->
        cond do
          not is_map_key(before, was) ->
            {:error, "#{collection}.#{name} was never called #{was}."}

          is_map_key(schema["fields"], was) ->
            {:error,
             "#{collection}.#{name} can't be the new name of #{was} while #{was} stays. Copy the values in a migration instead."}

          Enum.count(renamed, fn {_, other} -> other == was end) > 1 ->
            {:error, "#{collection} gives #{was} more than one new name."}

          true ->
            nil
        end
      end)
    end)
  end

  # Publishing neither adds nor deletes records, so the stored ids are the ones
  # a reference may name.
  defp linked(name, pairs, schema, ids) do
    links =
      for {field, %{"type" => "reference", "collection" => target}} <- schema["fields"],
          do: {field, target, Map.get(ids, target, MapSet.new())}

    Enum.find_value(links, :ok, fn {field, target, held} ->
      if Enum.any?(pairs, fn {_, record} -> record[field] && record[field] not in held end),
        do: {:error, "Some #{name} would refer to #{target} that aren't there through #{field}."}
    end)
  end

  # Counts what records hold before and not after, however it went away: a field
  # left out, a rename onto another field, or a migration that empties it.
  defp removed(pairs, old, new) do
    moves = moves(old, new)

    for {field, %{"title" => title}} <- old["fields"],
        now = Map.get(moves, field, field),
        count =
          Enum.count(pairs, fn {before, record} ->
            before[field] not in [nil, ""] and record[now] in [nil, ""]
          end),
        count > 0,
        do: {"#{old["title"]}: #{title}", count}
  end

  defp code(files, version, plan, number, scope) do
    app = %{
      "format" => 1,
      "version" => number,
      "app" => version["app"],
      "published_by" => scope.user_id,
      "approved_by" => plan.approved_by,
      "request_id" => plan.request_id,
      "published_at" => context().now
    }

    written = %{
      "app.json" => Jason.encode!(app, pretty: true) <> "\n",
      "logic.lua" => version["logic"],
      "tests.lua" => version["tests"]
    }

    written =
      if version["migration"],
        do: Map.put(written, "migrations/#{number}.lua", version["migration"]),
        else: written

    if plan.bundle do
      Map.merge(written, %{"screen.tsx" => version["screen"], "screen.js" => plan.bundle})
    else
      for path <- ~w(screen.tsx screen.js),
          is_map_key(files, path),
          into: written,
          do: {path, :delete}
    end
  end

  defp fits(changes) do
    size =
      Enum.reduce(changes, 0, fn {path, change}, sum ->
        sum + byte_size(path) + if(change == :delete, do: 0, else: byte_size(change))
      end)

    large =
      Enum.find(changes, fn {_, change} ->
        is_binary(change) and byte_size(change) > Git.max_file_bytes()
      end)

    cond do
      large ->
        {:error, "#{elem(large, 0)} would be over #{div(Git.max_file_bytes(), 1024)} KB."}

      size > @max_commit_bytes ->
        {:error, "This changes more data than one version can. Split it into smaller versions."}

      true ->
        :ok
    end
  end
end
