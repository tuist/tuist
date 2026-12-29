defmodule Atlas.Accounts.ContextCapture do
  @moduledoc "Records a caller's dated account summary and schedules sales reconciliation once."

  import Ecto.Query

  alias Atlas.Accounts.Account
  alias Atlas.Accounts.Event
  alias Atlas.Accounts.Workers.ReconcileSales
  alias Atlas.Audit
  alias Atlas.Repo
  alias Atlas.Users.User
  alias Atlas.UUIDv7

  def capture(%Account{} = account, %User{id: author_id} = author, attrs) when is_binary(author_id) do
    with {:ok, submission_id} <- submission_id(attrs["submission_id"]),
         {:ok, summary} <- summary(attrs["summary"]),
         {:ok, occurred_at} <- occurred_at(attrs["occurred_at"]),
         :ok <- validate_time(occurred_at) do
      evidence = %{
        account_id: account.id,
        author_id: author_id,
        external_id: "#{author_id}:#{submission_id}",
        source: "account_context",
        kind: "account_context",
        title: "Account context",
        body: summary,
        occurred_at: occurred_at
      }

      Repo.transact(fn -> insert_or_replay(evidence, author) end)
    end
  end

  defp insert_or_replay(evidence, author) do
    row = Map.merge(evidence, %{id: UUIDv7.generate(), inserted_at: NaiveDateTime.utc_now(:second)})

    opts = [on_conflict: :nothing, conflict_target: [:source, :external_id], returning: true]

    case Repo.insert_all(Event, [row], opts) do
      {1, [event]} ->
        recorded(event, author)

      {0, []} ->
        event = Repo.get_by!(Event, source: evidence.source, external_id: evidence.external_id)

        if Map.take(event, Map.keys(evidence)) == evidence do
          {:ok, {event, :duplicate}}
        else
          {:error, "This submission_id already identifies different account context. Use a new ID for new evidence."}
        end
    end
  end

  defp recorded(event, author) do
    Account
    |> where(
      [a],
      a.id == ^event.account_id and (is_nil(a.latest_activity_at) or a.latest_activity_at < ^event.occurred_at)
    )
    |> Repo.update_all(set: [latest_activity_at: event.occurred_at])

    case Oban.insert(ReconcileSales.new(%{"account_id" => event.account_id})) do
      {:ok, _job} ->
        Audit.record(
          "account_context.captured",
          %{
            actor_id: author.id,
            actor_email: author.email,
            actor_name: author.name,
            target_type: "account_event",
            target_id: event.id,
            metadata: %{account_id: event.account_id, path: "/commercial/sales/accounts/#{event.account_id}"}
          }
        )

        {:ok, {event, :created}}

      {:error, _reason} ->
        {:error, "Could not queue sales reconciliation. Retry with the same submission_id."}
    end
  end

  defp submission_id(value) do
    if is_binary(value) and Regex.match?(~r/\A[A-Za-z0-9._:-]{1,128}\z/, value) do
      {:ok, value}
    else
      {:error, "Provide a submission_id of 1–128 letters, digits, dots, underscores, colons or hyphens."}
    end
  end

  defp summary(value) do
    if is_binary(value) and String.trim(value) != "" and String.length(value) <= 1000 and
         not String.contains?(value, ["\n", "\r", "\0"]) do
      {:ok, String.trim(value)}
    else
      {:error, "Provide a one-line summary of up to 1000 characters, not a transcript."}
    end
  end

  defp validate_time(time) do
    if DateTime.after?(time, DateTime.utc_now()), do: {:error, "The observation cannot be in the future."}, else: :ok
  end

  defp occurred_at(value) when is_binary(value) do
    with {:error, _} <- DateTime.from_iso8601(value),
         {:ok, date} <- Date.from_iso8601(value) do
      {:ok, DateTime.new!(date, ~T[00:00:00])}
    else
      {:ok, datetime, _offset} -> {:ok, DateTime.truncate(datetime, :second)}
      {:error, _} -> occurred_at(nil)
    end
  end

  defp occurred_at(_), do: {:error, "Provide occurred_at as YYYY-MM-DD or an ISO 8601 timestamp with a timezone."}
end
