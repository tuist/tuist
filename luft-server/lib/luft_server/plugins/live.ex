defmodule LuftServer.Plugins.Live do
  @moduledoc """
  A published plugin in use: opening it, listing its records and running its
  actions. Callers pass a scope loaded for the acting person; every member may
  read, and people who may write in the organization may act.

  An action's records are committed against exactly what it read. When someone
  else wrote in between, the action runs again on the new state. Recent requests
  are kept in `requests.json` in the same commit, so a client that never heard
  back can repeat one safely.
  """

  alias LuftServer.Config
  alias LuftServer.Git
  alias LuftServer.Plugins.App
  alias LuftServer.Plugins.Logic
  alias LuftServer.Plugins.Records
  alias LuftServer.Plugins.Release

  @registry __MODULE__.Slots
  @slots 3
  @all_slots 4
  @slot_wait_ms 3_000
  @attempts 10
  @kept_requests 50
  @kept_result_bytes 2_048

  def child_spec(_), do: Registry.child_spec(keys: :duplicate, name: @registry)

  @doc "What a client needs to draw the plugin: its contract and its built screen."
  def open(scope, id) do
    session(scope, id, fn git, _head, files, live ->
      with {:ok, screen} <- Release.text(git, files, "screen.js") do
        {:ok,
         Map.merge(live["app"], %{
           "id" => id,
           "version" => live["version"],
           "screen" => screen,
           "can_act" => scope.can_create_threads
         })}
      end
    end)
  end

  def query(scope, id, collection, options) do
    slot(scope, fn deadline ->
      session(scope, id, fn git, _head, files, live ->
        git
        |> records(files, live, Ecto.UUID.generate(), deadline)
        |> Records.query(collection, options)
        |> explain()
      end)
    end)
  end

  @doc """
  Runs an action. `request_id` is the client's own UUID, the same when it retries.
  `version` is the one the person was looking at, or nil: what they agreed to may
  mean something else in another.
  """
  def act(scope, id, name, request_id, input, version \\ nil) do
    with true <- scope.can_create_threads || {:error, :forbidden},
         {:ok, ^request_id} <- Ecto.UUID.cast(request_id),
         true <- is_map(input) || {:error, {:invalid, "Give the input as named fields."}} do
      call = %{
        plugin: id,
        action: name,
        request_id: request_id,
        input: input,
        version: version,
        digest: digest(input)
      }

      slot(scope, &attempt(scope, Map.put(call, :deadline, &1), @attempts))
    else
      {:error, _} = error -> error
      _ -> {:error, {:invalid, "Give a request id."}}
    end
  end

  defp attempt(scope, call, left) do
    result = session(scope, call.plugin, &run(&1, &2, &3, &4, scope, call))

    if result == {:error, :revision_conflict} and left > 1 and now() < call.deadline do
      # Writers that collided once shouldn't collide again in step.
      Process.sleep(:rand.uniform(20 * (@attempts - left + 1)))
      attempt(scope, call, left - 1)
    else
      result
    end
  end

  defp digest(input) do
    :sha256
    |> :crypto.hash(:erlang.term_to_binary(input, [:deterministic]))
    |> Base.encode16(case: :lower)
  end

  defp run(git, head, files, live, scope, call) do
    %{action: name, request_id: request_id, digest: digest} = call

    with {:ok, requests} <- requests(git, files),
         nil <- Enum.find(requests, &(&1["id"] == request_id and &1["user"] == scope.user_id)),
         :ok <- same_version(live, call.version),
         {:ok, action} <- action(live, name),
         # Two people's requests never name the same record, even with one id.
         records =
           records(
             git,
             files,
             live,
             Uniq.UUID.uuid5(request_id, "#{scope.user_id}"),
             call.deadline
           ),
         {:ok, input} <- input(records, action, call.input),
         {:ok, logic} <- Release.text(git, files, "logic.lua"),
         context = %{user_id: scope.user_id, now: records.now},
         {:ok, result, records} <-
           explain(
             Logic.call([{"logic.lua", logic}], ["actions", name], [input], records, context)
           ) do
      changes = Records.changes(records)

      if changes == %{} do
        {:ok, %{"result" => result}}
      else
        kept = if byte_size(Jason.encode!(result)) <= @kept_result_bytes, do: result

        request = %{
          "id" => request_id,
          "user" => scope.user_id,
          "action" => name,
          "input" => digest,
          "result" => kept
        }

        ring = Jason.encode!(Enum.take([request | requests], @kept_requests))
        changes = Map.put(changes, "requests.json", ring)

        with :ok <-
               Git.commit_on(
                 git,
                 scope,
                 Release.branch(call.plugin),
                 head,
                 "Run #{name}",
                 changes
               ),
             do: {:ok, %{"result" => result}}
      end
    else
      %{"action" => ^name, "input" => ^digest, "result" => result} ->
        {:ok, %{"result" => result, "repeated" => true}}

      %{} ->
        {:error, {:invalid, "This already went through with what was entered first."}}

      error ->
        error
    end
  end

  defp same_version(%{"version" => version}, seen) when seen in [nil, version], do: :ok

  defp same_version(_live, _seen),
    do: {:error, {:invalid, "This plugin has changed since you opened it. Open it again."}}

  defp action(live, name) do
    case live["app"]["actions"][name] do
      nil -> {:error, :not_found}
      action -> {:ok, action}
    end
  end

  defp input(records, %{"record" => collection} = action, input) when is_binary(collection) do
    {id, input} = Map.pop(input, "id")

    with {:ok, record, _} when is_map(record) <-
           explain(Records.call(records, "get", [collection, id])),
         {:ok, input} <- explain(App.values(action["input"], input)) do
      {:ok, Map.put(input, "id", id)}
    else
      {:ok, nil, _} -> {:error, {:invalid, "That record isn't there any more."}}
      error -> error
    end
  end

  defp input(_records, action, input), do: explain(App.values(action["input"], input))

  defp requests(git, files) do
    case Release.text(git, files, "requests.json") do
      {:ok, nil} -> {:ok, []}
      {:ok, bytes} -> with({:error, _} <- Jason.decode(bytes), do: {:error, :damaged_plugin})
      error -> error
    end
  end

  # A list reads every record of its collection, one by one. Each read has its own
  # timeout, so without a deadline slow storage could hold a slot for minutes.
  defp records(git, files, live, request_id, deadline) do
    %Records{
      app: live["app"],
      files: files,
      read: &if(now() < deadline, do: Git.object(git, &1), else: {:error, :unavailable}),
      request_id: request_id,
      now: DateTime.utc_now(:second) |> DateTime.to_iso8601()
    }
  end

  defp now, do: System.monotonic_time(:millisecond)

  defp session(%{organization_id: nil}, _id, _fun), do: {:error, :not_found}

  defp session(scope, id, fun) do
    Git.session(scope.organization_id, fn git ->
      # Caught in here, so that Git.session still translates and logs the reason.
      try do
        with {:ok, {head, files}} <- Git.branch(git, Release.branch(id)),
             {:ok, live} <- Release.live(git, files) do
          fun.(git, head, files, live)
        else
          {:ok, nil} -> {:error, :not_found}
          error -> error
        end
      catch
        {:storage, reason} -> {:error, reason}
      end
    end)
  end

  # Each call may hold 32 MB of records and 64 MB of Lua, so all of them together
  # have to fit this server, and one organization can't take every slot. A call
  # waits its turn for a few seconds, so colleagues acting together aren't refused.
  defp slot(scope, fun, waited \\ 0) do
    {:ok, _} = Registry.register(@registry, scope.organization_id, nil)
    {:ok, _} = Registry.register(@registry, :all, nil)

    result =
      try do
        if length(Registry.lookup(@registry, scope.organization_id)) <= @slots and
             length(Registry.lookup(@registry, :all)) <= @all_slots,
           do: fun.(now() + Config.plugin_call_ms()),
           else: :full
      after
        Registry.unregister(@registry, scope.organization_id)
        Registry.unregister(@registry, :all)
      end

    case result do
      :full when waited < @slot_wait_ms ->
        pause = Enum.random(10..60)
        Process.sleep(pause)
        slot(scope, fun, waited + pause)

      :full ->
        {:error, :busy}

      result ->
        result
    end
  end

  # Sentences are for the person or the plugin's author; atoms are Luft's own.
  defp explain({:error, message, _records}), do: {:error, {:invalid, message}}

  defp explain({:error, message}) when is_binary(message),
    do:
      {:error,
       {:invalid, String.replace(message, ~r/^logic\.lua:\d+: | \(at logic\.lua(:\d+)?\)$/, "")}}

  defp explain(result), do: result
end
