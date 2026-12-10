defmodule LuftServer.Home do
  @moduledoc "Private, bounded snapshots of attention, rebuilt on visits rather than a live task graph."
  import Ecto.Query

  alias Ecto.Changeset
  alias LuftServer.Home.Context
  alias LuftServer.Home.Generator
  alias LuftServer.Home.Snapshot
  alias LuftServer.Home.State
  alias LuftServer.Home.Worker
  alias LuftServer.Repo
  alias LuftServer.Sessions
  alias LuftServer.Threads
  alias LuftServer.Threads.Message
  alias LuftServer.Tuist.Scope

  @recipe 1
  @refresh_seconds 300
  @expiry_seconds 1800
  @lease_seconds 180

  def fetch(scope, session, handle, force \\ false) do
    with :ok <- Threads.authorize_reader(scope),
         true <- session.user_sub == to_string(scope.user_id) do
      Repo.transact(fn ->
        Repo.insert!(%State{account_id: scope.account_id, user_id: scope.user_id},
          on_conflict: :nothing,
          conflict_target: [:account_id, :user_id]
        )

        state = lock_state(scope.account_id, scope.user_id)
        now = DateTime.utc_now(:second)
        stored = Repo.get_by(Snapshot, state_id: state.id)
        snapshot = visible_snapshot(scope, stored)
        pending = pending?(state, now)
        recent_failure = not is_nil(state.failed_at) and DateTime.diff(now, state.failed_at) < 60
        throttled = not is_nil(state.requested_at) and DateTime.diff(now, state.requested_at) < 30
        due = is_nil(snapshot) or DateTime.diff(now, snapshot.generated_at) >= @refresh_seconds

        status =
          cond do
            pending -> "refreshing"
            snapshot -> "ready"
            true -> "unavailable"
          end

        if not pending and not recent_failure and (due or (force and not throttled)) do
          generation = state.requested_generation + 1

          # Automatic retries keep the last failure reason, so Home does not flip
          # between "preparing" and the reason every minute; an explicit refresh clears it.
          Repo.update!(
            Changeset.change(state,
              requested_generation: generation,
              requested_at: now,
              failed_at: nil,
              failure_reason: if(force, do: nil, else: state.failure_reason)
            )
          )

          %{
            "account_id" => scope.account_id,
            "user_id" => scope.user_id,
            "session_id" => session.id,
            "account_handle" => handle,
            "generation" => generation
          }
          |> Worker.new()
          |> Oban.insert!()

          {:ok, envelope(snapshot, "refreshing", if(force, do: nil, else: state.failure_reason))}
        else
          {:ok, envelope(snapshot, status, state.failure_reason)}
        end
      end)
    else
      false -> {:error, :unauthorized}
      error -> error
    end
  end

  @doc "Runs only under the exact session that requested this generation."
  def generate(args) do
    with {:ok, session, scope} <- delegation(args),
         %State{} = state <-
           Repo.get_by(State, account_id: args["account_id"], user_id: args["user_id"]),
         true <-
           state.requested_generation == args["generation"] and
             state.completed_generation < args["generation"],
         {:ok, context} <- context(scope, state),
         {:ok, result} <-
           Generator.generate(session, scope, context, fn -> authorized?(args, context) end),
         {:ok, _session, fresh_scope} <- delegation(args) do
      publish(args, fresh_scope, context, result)
    else
      false -> :ok
      nil -> :ok
      {:error, :not_connected} -> fail(args, "chatgpt_not_connected")
      {:error, :provider_auth} -> fail(args, "chatgpt_reconnect")
      _ -> fail(args, "generation_failed")
    end
  end

  defp context(scope, state) do
    previous = Repo.get_by(Snapshot, state_id: state.id)
    previous_ids = if previous, do: Enum.map(previous.items, & &1["thread_id"]), else: []

    # Thread writes take the same rows' locks, so excerpts and revisions agree.
    # No model call or upstream request holds these short-lived read locks.
    Repo.transact(fn ->
      {:ok, Context.build(scope, previous_ids)}
    end)
  end

  defp publish(args, scope, context, result) do
    Repo.transact(fn ->
      state = lock_state(args["account_id"], args["user_id"])
      now = DateTime.utc_now(:second)

      cond do
        state.requested_generation != args["generation"] or
            state.completed_generation >= args["generation"] ->
          {:ok, :superseded}

        not sources_readable?(scope, sources(context)) ->
          {:error, :forbidden}

        true ->
          Repo.delete_all(from s in Snapshot, where: s.state_id == ^state.id)

          Repo.insert!(%Snapshot{
            state_id: state.id,
            generation: args["generation"],
            recipe_version: @recipe,
            items: result.items,
            opener: result.opener,
            sources: sources(context),
            generated_at: now,
            expires_at: Enum.min([DateTime.add(now, @expiry_seconds) | result.expiries], DateTime)
          })

          Repo.update!(
            Changeset.change(state,
              completed_generation: args["generation"],
              failed_at: nil,
              failure_reason: nil
            )
          )

          {:ok, :published}
      end
    end)
    |> case do
      {:ok, _} -> :ok
      _ -> fail(args, "generation_failed")
    end
  end

  defp fail(args, reason) do
    Repo.transact(fn ->
      state = lock_state(args["account_id"], args["user_id"])

      if not is_nil(state) and state.requested_generation == args["generation"] and
           state.completed_generation < args["generation"] do
        Repo.update!(
          Changeset.change(state,
            completed_generation: args["generation"],
            failed_at: DateTime.utc_now(:second),
            failure_reason: reason
          )
        )
      end

      {:ok, :failed}
    end)

    :ok
  end

  defp delegation(args) do
    with session when not is_nil(session) <- Sessions.get_by_id(args["session_id"]),
         true <- session.user_sub == to_string(args["user_id"]),
         {:ok, scope} <- Scope.load(session, args["account_handle"]),
         true <- scope.account_id == args["account_id"] and scope.user_id == args["user_id"],
         :ok <- Threads.authorize_reader(scope) do
      {:ok, session, scope}
    else
      _ -> {:error, :unauthorized}
    end
  end

  defp authorized?(args, context) do
    case delegation(args) do
      {:ok, _, scope} -> sources_readable?(scope, sources(context))
      _ -> false
    end
  end

  defp lock_state(account, user),
    do:
      Repo.one(
        from s in State,
          where: s.account_id == ^account and s.user_id == ^user,
          lock: "FOR UPDATE"
      )

  defp pending?(state, now),
    do:
      state.requested_generation > state.completed_generation and
        DateTime.diff(now, state.requested_at) < @lease_seconds

  # An expired snapshot stays visible, marked stale by its expiry, until a newer one
  # replaces it, so a failed refresh never empties Home. Source access is still
  # rechecked on every read.
  defp visible_snapshot(_scope, nil), do: nil

  defp visible_snapshot(scope, snapshot) do
    if snapshot.recipe_version == @recipe and sources_readable?(scope, snapshot.sources),
      do: snapshot
  end

  defp sources(context),
    do:
      Enum.map(
        context,
        &%{
          "thread_id" => &1.id,
          "revision" => &1.revision,
          "message_ids" => Enum.map(&1.messages, fn m -> m.id end)
        }
      )

  defp sources_readable?(scope, sources) do
    ids = Enum.map(sources, & &1["thread_id"])
    messages = Enum.flat_map(sources, & &1["message_ids"])

    readable =
      Repo.aggregate(from(t in Threads.readable_query(scope), where: t.id in ^ids), :count)

    existing =
      Repo.aggregate(from(m in Message, where: m.thread_id in ^ids and m.id in ^messages), :count)

    readable == length(ids) and existing == length(messages)
  end

  defp envelope(snapshot, status, reason) do
    %{
      status: status,
      reason: reason,
      snapshot: snapshot && Map.take(snapshot, [:items, :opener, :generated_at, :expires_at]),
      refresh_after_seconds: if(status == "refreshing", do: 3, else: 60)
    }
  end
end
