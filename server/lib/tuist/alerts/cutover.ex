defmodule Tuist.Alerts.Cutover do
  @moduledoc """
  Operator-only handoff, one rule per transaction. Apply the additive migration,
  deploy marker-aware web and worker processes everywhere and leave the legacy
  cron running for at least seven days. Count `alert_rule_shadow` log lines by
  outcome, category and decision pair over that window. Expect one per rule
  check (including retries); investigate gaps, mismatches and errors by rule ID
  before proceeding. This compares trigger eligibility, not Slack acceptance.
  The shadow does not publish, enqueue, write history or repeat analytics reads.

  Pause legacy scheduling and drain AlertWorker on every replica. In a release
  console call `Tuist.Alerts.Cutover.migrate_batch(legacy_workers_drained: true,
  limit: 25, after: nil)`. Save the per-rule results for rollback. Pass the
  returned `next_cursor` as `after:` until nil. Each call attempts at most 100
  rules, each in its own transaction. Restart from nil after an interruption or
  to retry failed rules: markers exclude completed work. Resume legacy scheduling
  for remaining rules. No release hook runs this. Rules without a usable
  destination stay on the legacy path.

  To revert, pause automation evaluations, drain evaluations and pending Slack
  deliveries across replicas and call `rollback(rule_id, automation_deliveries_drained: true)`
  for each migrated rule before downgrading. Resume legacy scheduling afterwards.
  This restores the original rule, not later edits to its automation. Its disabled
  automation and revision history remain available for inspection. If shared,
  the remaining projects keep an explicit selection so the next save cannot
  re-enroll the restored project.
  """
  import Ecto.Query

  alias Ecto.Changeset
  alias Tuist.Alerts
  alias Tuist.Alerts.AlertRule
  alias Tuist.Automations
  alias Tuist.Automations.AccountRules
  alias Tuist.Automations.Alerts.Alert
  alias Tuist.Automations.Regressions
  alias Tuist.Repo
  alias Tuist.Slack

  require Logger

  def migrate_batch(opts \\ []) do
    limit = Keyword.get(opts, :limit, 25)
    cursor = Keyword.get(opts, :after)

    cond do
      opts[:legacy_workers_drained] != true -> {:error, :legacy_workers_not_drained}
      limit not in 1..100 -> {:error, :invalid_limit}
      not is_nil(cursor) and UUIDv7.cast(cursor) == :error -> {:error, :invalid_cursor}
      true -> migrate_page(cursor, limit)
    end
  end

  defp migrate_page(cursor, limit) do
    query =
      from(r in AlertRule, where: is_nil(r.migrated_automation_id), order_by: r.id, select: r.id, limit: ^(limit + 1))

    query = if cursor, do: where(query, [r], r.id > ^cursor), else: query
    {ids, rest} = Enum.split(Repo.all(query), limit)
    results = Enum.map(ids, &{&1, migrate(&1, legacy_workers_drained: true)})
    {:ok, %{results: results, next_cursor: if(rest != [], do: List.last(ids))}}
  end

  def migrate(id, opts \\ [])

  def migrate(id, legacy_workers_drained: true) do
    Repo.transaction(fn ->
      case lock_rule(id) do
        %{migrated_automation_id: nil} = rule -> migrate_rule(rule)
        rule -> rule.migrated_automation_id
      end
    end)
  end

  def migrate(_, _), do: {:error, :legacy_workers_not_drained}

  defp lock_rule(id) do
    Repo.one(from(r in AlertRule, where: r.id == ^id, lock: "FOR UPDATE")) || Repo.rollback(:not_found)
  end

  defp migrate_rule(rule) do
    # An executing job could have read the old owner before our lock. Jobs
    # starting later block on get_alert_rule's FOR SHARE and see the marker.
    if Repo.exists?(
         from(j in Oban.Job,
           where: j.worker == "Tuist.Alerts.Workers.AlertWorker" and j.state == "executing",
           where: j.args["alert_rule_id"] == ^rule.id
         )
       ),
       do: Repo.rollback(:legacy_workers_not_drained)

    rule = Repo.preload(rule, project: [account: :slack_installation])

    with {:ok, attrs, _condition} <- prepare(rule),
         {:ok, alert} <- Automations.create_alert(attrs, source: "alert_rule_migration") do
      state = Regressions.migrated_state(rule, Alerts.get_latest_alert(rule.id))
      Repo.insert!(%{state | alert_id: alert.id})
      Repo.update!(Changeset.change(rule, migrated_automation_id: alert.id))
      alert.id
    else
      {:error, reason} when is_atom(reason) -> Repo.rollback(reason)
      {:error, _} -> Repo.rollback(:invalid_automation)
    end
  end

  def shadow(rule, latest, now, legacy, sample) do
    migrated = shadow_decision(rule, latest, now, sample)
    outcome = if migrated == legacy, do: :match, else: :mismatch
    level = if outcome == :match, do: :info, else: :warning

    Logger.log(
      level,
      "alert_rule_shadow outcome=#{outcome} rule_id=#{rule.id} category=#{rule.category} legacy=#{legacy} migrated=#{migrated}"
    )

    {outcome, migrated}
  catch
    _, _ ->
      # Never log exception details: conversion handles webhook credentials.
      Logger.warning("alert_rule_shadow outcome=error rule_id=#{rule.id} category=#{rule.category} legacy=#{legacy}")
      :error
  end

  defp shadow_decision(rule, latest, now, sample) do
    case prepare(rule) do
      {:ok, _attrs, condition} ->
        Regressions.shadow_decision(condition, Regressions.migrated_state(rule, latest), now, sample)

      {:error, reason} ->
        reason
    end
  end

  defp prepare(rule) do
    attrs = %{
      name: rule.name,
      project_id: rule.project_id,
      monitor_type: Atom.to_string(rule.category),
      trigger_config: AlertRule.condition_config(rule),
      cadence: "10m"
    }

    with {:ok, condition} <- Regressions.migrated_condition(attrs, rule),
         {:ok, action} <- action(rule) do
      attrs = Map.put(attrs, :trigger_actions, [action])
      if Alert.changeset(attrs).valid?, do: {:ok, attrs, condition}, else: {:error, :invalid_automation}
    end
  end

  defp action(%{slack_channel_id: channel}) when channel in [nil, ""], do: {:error, :missing_channel}

  defp action(rule) do
    action = %{
      "type" => "send_slack",
      "channel" => rule.slack_channel_id,
      "channel_name" => rule.slack_channel_name,
      "message" => "*{{automation.name}}* triggered."
    }

    if rule.slack_webhook_url in [nil, ""] do
      if Regressions.bot_available?(rule), do: {:ok, action}, else: {:error, :slack_unavailable}
    else
      case Slack.encrypt_webhook_url(rule.slack_webhook_url) do
        {:ok, encrypted} -> {:ok, Map.put(action, "webhook_url_encrypted", encrypted)}
        {:error, _} -> {:error, :invalid_webhook_url}
      end
    end
  end

  def rollback(id, opts \\ [])

  def rollback(id, automation_deliveries_drained: true) do
    Repo.transaction(fn ->
      rule = Repo.get(AlertRule, id) || Repo.rollback(:not_found)

      if alert_id = rule.migrated_automation_id do
        AccountRules.lock_project_account(rule.project_id)
        alert = Repo.one(from(a in Alert, where: a.id == ^alert_id, lock: "FOR UPDATE"))
        if lock_rule(id).migrated_automation_id != alert_id, do: Repo.rollback(:ownership_changed)

        if alert, do: disable_automation(alert)
        Repo.update!(Changeset.change(rule, migrated_automation_id: nil))
      end

      id
    end)
  end

  def rollback(_, _), do: {:error, :automation_deliveries_not_drained}

  defp disable_automation(%Alert{account_rule_id: id} = alert) when not is_nil(id) do
    detached = Repo.update!(Changeset.change(alert, account_rule_id: nil))
    shared = Repo.get!(AccountRules, id)

    if Repo.exists?(from a in Alert, where: a.account_rule_id == ^id) do
      Repo.update!(Changeset.change(shared, all_projects: false))
    else
      Repo.delete!(shared)
    end

    disable_automation(detached)
  end

  defp disable_automation(alert) do
    case Automations.update_alert(alert, %{enabled: false}, source: "alert_rule_rollback") do
      {:ok, _} -> :ok
      {:error, _} -> Repo.rollback(:cannot_disable_automation)
    end
  end
end
