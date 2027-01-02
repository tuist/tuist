defmodule Tuist.ReportActor do
  @moduledoc """
  Attribution is independent of publishing authorization. A reported identifier
  is an opaque, organization-scoped claim, never a credential or a user lookup.
  """

  use Gettext, backend: TuistWeb.Gettext

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.CommandEvents.Event
  alias Tuist.Repo
  alias Tuist.Shards.TestReport
  alias Tuist.Tests.Test

  @fields [:actor_account_id, :claimed_actor_id, :submission_auth]

  def fields, do: @fields

  def preload(nil), do: nil
  def preload([]), do: []
  def preload([%schema{} | _] = records), do: Repo.preload(records, actor_associations(schema))
  def preload(%schema{} = record), do: Repo.preload(record, actor_associations(schema))

  defp actor_associations(schema) do
    Enum.filter([:actor_account, :ran_by_account, :built_by_account], &(&1 in schema.__schema__(:associations)))
  end

  def valid_identifier?(value) when is_binary(value) do
    byte_size(value) in 1..128 and String.valid?(value) and
      Regex.match?(~r/\A[\x21-\x7e]+\z/, value)
  end

  def valid_identifier?(_), do: false

  def attributes(conn), do: Map.fetch!(conn.assigns, :report_actor)

  def filter_key(%{account: %Account{id: id}}), do: id
  def filter_key(%{account: nil, id: id}), do: "user:#{id}"

  def filter("user:" <> id, op), do: %{field: :verified_user, op: op, value: String.to_integer(id)}
  def filter(id, op), do: %{field: :verified_actor, op: op, value: id}

  def verified_user_filter(query, %Flop.Filter{op: op, value: id}, opts) do
    predicate =
      case {opts[:case_run], query.from.source} do
        {true, {"reported_test_case_runs", _}} ->
          selected =
            from(t in {"latest_shard_test_reports", TestReport},
              where: ^opts[:report_scope],
              where: t.actor_user_id == ^id,
              select: fragment("tuple(?, ?, ?)", t.project_id, t.id, t.shard_index)
            )

          dynamic(
            [r],
            fragment("tuple(?, ?, ifNull(?, -1))", r.project_id, r.test_run_id, r.shard_index) in subquery(selected)
          )

        {true, _} ->
          legacy =
            from(t in Test,
              hints: ["FINAL"],
              where: ^opts[:report_scope],
              where: t.actor_user_id == ^id,
              select: fragment("tuple(?, ?)", t.project_id, t.id)
            )

          reports =
            from(t in TestReport,
              where: ^opts[:report_scope],
              where: t.actor_user_id == ^id,
              select: fragment("tuple(?, ?, ?)", t.project_id, t.id, t.fact_set_id)
            )

          # ClickHouse evaluates both tuple lookups even for legacy cases,
          # whose nullable fact-set UUID cannot be cast to a non-null set key.
          dynamic(
            [r],
            (is_nil(fragment("shard_report_id")) and
               fragment("tuple(?, ?)", r.project_id, r.test_run_id) in subquery(legacy)) or
              (not is_nil(fragment("shard_report_id")) and
                 fragment("tuple(?, ?, assumeNotNull(shard_report_id))", r.project_id, r.test_run_id) in subquery(reports))
          )

        _ ->
          dynamic([r], fragment("ifNull(?, 0)", r.actor_user_id) == ^id)
      end

    if op == :==, do: where(query, ^predicate), else: where(query, ^dynamic(not (^predicate)))
  end

  def verified_account_filter(query, %Flop.Filter{op: :==, value: value}, _opts) do
    from(r in query, where: fragment("if(? = '', ?, ?)", r.submission_auth, r.account_id, r.actor_account_id) == ^value)
  end

  def verified_account_filter(query, %Flop.Filter{op: :!=, value: value}, _opts) do
    from(r in query, where: fragment("if(? = '', ?, ?)", r.submission_auth, r.account_id, r.actor_account_id) != ^value)
  end

  def claimed_actor_id(record) do
    claimed =
      case Map.get(record, :claimed_actor_id, "") do
        "" -> Map.get(Map.get(record, :custom_values) || %{}, "tuist.reported_user", "")
        value -> value
      end

    if valid_identifier?(claimed), do: claimed, else: ""
  end

  def actor(record, legacy_name \\ nil) do
    claimed = claimed_actor_id(record)
    submission = Map.get(record, :submission_auth, "")

    user_id =
      case record do
        %Event{user_id: id} when submission == "token" -> id
        _ -> Map.get(record, :actor_user_id)
      end

    case Tuist.Accounts.author_account(Map.get(record, :actor_account), user_id) do
      %Account{name: name} ->
        presentation(name, :verified, submission, claimed, name)

      _ when is_integer(user_id) and user_id > 0 ->
        presentation("user:#{user_id}", :verified, submission, claimed)

      _ ->
        fallback_actor(record, claimed, submission, legacy_name)
    end
  end

  defp fallback_actor(record, claimed, "", legacy_name) do
    case legacy_name || legacy_account_name(record) do
      nil -> claimed_presentation(claimed, "")
      name -> presentation(name, :legacy, "", claimed)
    end
  end

  defp fallback_actor(_record, claimed, submission, _legacy_name) when claimed != "" do
    presentation(claimed, :reported, submission, claimed)
  end

  defp fallback_actor(_record, _claimed, submission, _legacy_name) do
    presentation(dgettext("dashboard", "Unknown"), :unknown, submission, "")
  end

  defp claimed_presentation("", submission), do: presentation(dgettext("dashboard", "Unknown"), :unknown, submission, "")
  defp claimed_presentation(claimed, submission), do: presentation(claimed, :reported, submission, claimed)

  defp presentation(name, source, submission, claimed, verified \\ nil) do
    %{
      name: name,
      source: source,
      submission_auth: submission,
      verified_account_handle: verified,
      claimed_actor_id: claimed
    }
  end

  defp legacy_account_name(record) do
    Enum.find_value([:ran_by_account, :built_by_account], fn association ->
      case Map.get(record, association) do
        %Account{name: name} -> name
        _ -> nil
      end
    end)
  end
end
