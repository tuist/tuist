defmodule Atlas.Accounts.Workers.DetectConversation do
  @moduledoc "Run inference outside the supervisor transaction, once per changed thread."
  use Oban.Worker,
    queue: :sales,
    priority: 3,
    max_attempts: 2,
    unique: [period: :infinity, states: [:available, :executing, :scheduled, :retryable]]

  alias Atlas.Accounts.Agents.ConversationAgent
  alias Atlas.Accounts.ConversationChecks
  alias Atlas.Accounts.ShadowObligation
  alias Atlas.Accounts.ShadowObligationCheck
  alias Atlas.Repo

  @impl true
  def perform(%Oban.Job{args: %{"account_id" => id, "thread" => thread}}) do
    with %{conversation_revisions: %{^thread => nil}} <- Repo.get(ShadowObligationCheck, id),
         [%{account_id: ^id} | _] = messages <- ConversationChecks.thread(ConversationChecks.group_ids(id), thread),
         input = Enum.map(messages, &Map.delete(&1, :account_id)),
         true <-
           byte_size(JSON.encode!(input)) <= 64_000 and
             not Enum.any?(messages, &String.ends_with?(&1.text, "[truncated]")),
         {:ok, %{"items" => candidates}} when is_list(candidates) <- ConversationAgent.extract(id, input),
         {:ok, review} <- ConversationAgent.adjudicate(id, input, candidates),
         {:ok, observations, complete} <- ConversationChecks.verify(thread, messages, candidates, review),
         {:ok, :saved} <- ShadowObligation.record_conversation(id, thread, messages, observations, complete) do
      :ok
    else
      nil -> :ok
      %ShadowObligationCheck{} -> :ok
      false -> {:cancel, :conversation_too_large}
      {:error, :changed} -> {:snooze, 5}
      _ -> {:error, :conversation_unverified}
    end
  end
end
