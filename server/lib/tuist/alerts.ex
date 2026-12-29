defmodule Tuist.Alerts do
  @moduledoc """
  Context module for managing alerts and alert rules.
  """
  import Ecto.Query

  alias Tuist.Alerts.Alert
  alias Tuist.Alerts.AlertRule
  alias Tuist.Automations.Alerts.Alert, as: Automation
  alias Tuist.Builds.Analytics, as: BuildsAnalytics
  alias Tuist.Bundles
  alias Tuist.Bundles.Bundle
  alias Tuist.Cache.Analytics, as: CacheAnalytics
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.Tests.Analytics, as: TestsAnalytics

  def get_project_alert_rules(%Project{id: project_id}) do
    AlertRule
    |> where([a], a.project_id == ^project_id and is_nil(a.migrated_automation_id))
    |> order_by([a], asc: a.inserted_at)
    |> Repo.all()
  end

  @doc "Returns a map of legacy rule IDs to live automation IDs for this project."
  def migrated_automation_ids(%Project{id: project_id}) do
    from(rule in AlertRule,
      join: automation in Automation,
      on: automation.id == rule.migrated_automation_id and automation.project_id == rule.project_id,
      where: rule.project_id == ^project_id,
      select: {rule.id, automation.id}
    )
    |> Repo.all()
    |> Map.new()
  end

  def get_alert_rule(id) do
    case Repo.one(from(r in AlertRule, where: r.id == ^id and is_nil(r.migrated_automation_id), lock: "FOR SHARE")) do
      nil -> {:error, :not_found}
      alert_rule -> {:ok, alert_rule}
    end
  end

  def create_alert_rule(attrs) do
    %AlertRule{}
    |> AlertRule.changeset(attrs)
    |> Repo.insert()
  end

  def update_alert_rule(%AlertRule{} = alert_rule, attrs) do
    with_legacy_rule(alert_rule, fn rule ->
      rule |> AlertRule.changeset(attrs) |> Repo.update()
    end)
  end

  def delete_alert_rule(%AlertRule{} = alert_rule) do
    with_legacy_rule(alert_rule, &Repo.delete/1)
  end

  defp with_legacy_rule(rule, operation) do
    Repo.transact(fn ->
      case Repo.one(
             from(r in AlertRule, where: r.id == ^rule.id and is_nil(r.migrated_automation_id), lock: "FOR UPDATE")
           ) do
        nil -> {:error, Ecto.Changeset.add_error(Ecto.Changeset.change(rule), :id, "is stale")}
        current -> operation.(current)
      end
    end)
  end

  def get_all_alert_rules do
    AlertRule
    |> where([r], is_nil(r.migrated_automation_id))
    |> Repo.all()
    |> Repo.preload(project: [:account])
  end

  def create_alert(attrs) do
    %Alert{}
    |> Alert.changeset(attrs)
    |> Repo.insert()
  end

  def cooldown_elapsed?(%AlertRule{id: alert_rule_id}) do
    cooldown_elapsed?(get_latest_alert(alert_rule_id), DateTime.utc_now())
  end

  def cooldown_elapsed?(nil, _now), do: true
  def cooldown_elapsed?(alert, now), do: DateTime.diff(now, alert.inserted_at, :hour) >= 24

  @doc """
  Evaluates an alert rule and returns triggered data if deviation exceeded.

  Returns:
  - `{:triggered, %{current: number, previous: number, deviation: float}}` if threshold exceeded
  - `:ok` if no alert needed
  """
  def evaluate(rule) do
    case measure(rule) do
      {:triggered, _} = result -> result
      _ -> :ok
    end
  end

  @doc "Returns :no_data or a {:triggered | :healthy, measurements} comparison."
  def measure(%AlertRule{category: :build_run_duration} = alert_rule) do
    opts =
      [limit: alert_rule.rolling_window_size, offset: 0]
      |> maybe_add_scheme(alert_rule.scheme)
      |> maybe_add_environment(alert_rule.environment)

    current = BuildsAnalytics.build_duration_metric_by_count(alert_rule.project_id, alert_rule.metric, opts)

    previous_opts =
      [limit: alert_rule.rolling_window_size, offset: alert_rule.rolling_window_size]
      |> maybe_add_scheme(alert_rule.scheme)
      |> maybe_add_environment(alert_rule.environment)

    previous = BuildsAnalytics.build_duration_metric_by_count(alert_rule.project_id, alert_rule.metric, previous_opts)

    compare(alert_rule, current, previous)
  end

  def measure(%AlertRule{category: :test_run_duration} = alert_rule) do
    opts =
      [limit: alert_rule.rolling_window_size, offset: 0]
      |> maybe_add_scheme(alert_rule.scheme)
      |> maybe_add_environment(alert_rule.environment)

    current = TestsAnalytics.test_duration_metric_by_count(alert_rule.project_id, alert_rule.metric, opts)

    previous_opts =
      [limit: alert_rule.rolling_window_size, offset: alert_rule.rolling_window_size]
      |> maybe_add_scheme(alert_rule.scheme)
      |> maybe_add_environment(alert_rule.environment)

    previous = TestsAnalytics.test_duration_metric_by_count(alert_rule.project_id, alert_rule.metric, previous_opts)

    compare(alert_rule, current, previous)
  end

  def measure(%AlertRule{category: :bundle_size} = alert_rule) do
    project = %Project{id: alert_rule.project_id}

    bundle_opts = maybe_add_bundle_name([git_branch: alert_rule.git_branch, fallback: false], alert_rule.bundle_name)

    with %Bundle{} = current_bundle <- Bundles.last_project_bundle(project, bundle_opts),
         %Bundle{} = previous_bundle <-
           Bundles.last_project_bundle(project, Keyword.put(bundle_opts, :bundle, current_bundle)) do
      size_field = bundle_size_field(alert_rule.metric)
      current_size = Map.get(current_bundle, size_field)
      previous_size = Map.get(previous_bundle, size_field)

      compare(alert_rule, current_size, previous_size)
    else
      nil -> :no_data
    end
  end

  def measure(%AlertRule{category: :cache_hit_rate} = alert_rule) do
    current_opts =
      [limit: alert_rule.rolling_window_size, offset: 0]
      |> maybe_add_environment(alert_rule.environment)
      |> maybe_add_git_branch(alert_rule.git_branch)

    previous_opts =
      [limit: alert_rule.rolling_window_size, offset: alert_rule.rolling_window_size]
      |> maybe_add_environment(alert_rule.environment)
      |> maybe_add_git_branch(alert_rule.git_branch)

    {current, previous} =
      CacheAnalytics.cache_hit_rate_metric_window_comparison(
        alert_rule.project_id,
        alert_rule.metric,
        current_opts,
        previous_opts
      )

    compare(alert_rule, current, previous)
  end

  def compare(_, current, previous) when is_nil(current) or is_nil(previous) or previous == 0, do: :no_data

  def compare(rule, current, previous) do
    delta = if rule.category == :cache_hit_rate, do: previous - current, else: current - previous
    deviation = delta / previous * 100
    status = if deviation >= rule.deviation_percentage, do: :triggered, else: :healthy
    {status, %{current: current, previous: previous, deviation: Float.round(deviation, 1)}}
  end

  defp bundle_size_field(:install_size), do: :install_size
  defp bundle_size_field(:download_size), do: :download_size

  defp maybe_add_scheme(opts, ""), do: opts
  defp maybe_add_scheme(opts, scheme), do: Keyword.put(opts, :scheme, scheme)

  defp maybe_add_git_branch(opts, nil), do: opts
  defp maybe_add_git_branch(opts, ""), do: opts
  defp maybe_add_git_branch(opts, git_branch), do: Keyword.put(opts, :git_branch, git_branch)

  defp maybe_add_environment(opts, :ci), do: Keyword.put(opts, :is_ci, true)
  defp maybe_add_environment(opts, :local), do: Keyword.put(opts, :is_ci, false)
  defp maybe_add_environment(opts, _), do: opts

  defp maybe_add_bundle_name(opts, ""), do: opts
  defp maybe_add_bundle_name(opts, bundle_name), do: Keyword.put(opts, :name, bundle_name)

  def get_latest_alert(alert_rule_id) do
    Alert
    |> where([a], a.alert_rule_id == ^alert_rule_id)
    |> order_by([a], desc: a.inserted_at)
    |> limit(1)
    |> Repo.one()
  end
end
