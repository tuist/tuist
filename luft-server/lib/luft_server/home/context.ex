defmodule LuftServer.Home.Context do
  @moduledoc "Bounded, deterministic discovery; previous prose is never evidence."
  import Ecto.Query

  alias LuftServer.Repo
  alias LuftServer.Threads
  alias LuftServer.Threads.Message

  def build(scope, previous_ids) do
    query =
      from t in Threads.readable_query(scope),
        where: t.status == :active,
        where: not t.snoozed_until_needed,
        where: is_nil(t.snoozed_until) or t.snoozed_until <= ^DateTime.utc_now(),
        order_by: [desc: t.updated_at, desc: t.id],
        lock: "FOR SHARE"

    handle = scope.people |> Enum.find(&(&1.id == scope.user_id)) |> then(&(&1 && &1.handle))
    pattern = "(^|[^A-Za-z0-9_.@-])@" <> Regex.escape(handle || "") <> "([^A-Za-z0-9-]|$)"

    mentions =
      if handle do
        mentioned =
          from m in Message,
            where: m.kind == "human" and m.author_id != ^scope.user_id,
            where: fragment("? ~* ?", m.body, ^pattern),
            select: m.thread_id

        Repo.all(from t in query, where: t.id in subquery(mentioned), limit: 6)
      else
        []
      end

    recent = Repo.all(from t in query, limit: 8)
    previous = Repo.all(from t in query, where: t.id in ^previous_ids, limit: 4)
    reasons = Map.new(mentions, &{&1.id, "mention"})
    reasons = Enum.reduce(recent, reasons, &Map.put_new(&2, &1.id, "participation"))
    reasons = Enum.reduce(previous, reasons, &Map.put_new(&2, &1.id, "carry_forward"))

    (mentions ++ recent ++ previous)
    |> Enum.uniq_by(& &1.id)
    |> Enum.map(&thread_context(&1, scope.user_id, pattern, reasons[&1.id]))
  end

  defp thread_context(thread, user_id, pattern, reason) do
    messages =
      from m in Message, where: m.thread_id == ^thread.id and m.kind in ["human", "assistant"]

    recent = Repo.all(from m in messages, order_by: [desc: m.position], limit: 8)

    anchor =
      Repo.one(
        from m in messages,
          where: m.author_id == ^user_id or fragment("? ~* ?", m.body, ^pattern),
          order_by: [desc: m.position],
          limit: 1
      )

    surrounding =
      if anchor,
        do:
          Repo.all(
            from m in messages,
              where: m.position >= ^anchor.position,
              order_by: m.position,
              limit: 3
          ),
        else: []

    evidence =
      (surrounding ++ recent)
      |> Enum.uniq_by(& &1.id)
      |> Enum.sort_by(& &1.position)
      |> Enum.map(fn m ->
        %{
          id: m.id,
          position: m.position,
          kind: m.kind,
          author_id: m.author_id,
          body: String.slice(m.body || "", 0, 600),
          truncated: String.length(m.body || "") > 600,
          inserted_at: m.inserted_at
        }
      end)

    %{
      id: thread.id,
      revision: thread.revision,
      title: String.slice(thread.title || "Conversation", 0, 160),
      goal: String.slice(thread.goal || "", 0, 400),
      agent_status: thread.agent_status,
      reason: reason,
      partial_history: true,
      messages: evidence
    }
  end
end
