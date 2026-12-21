defmodule Tuist.Automations.Regressions do
  @moduledoc "Project metric transitions. Only migrated rules repeat on a 24-hour cooldown."
  import Ecto.Query

  alias Ecto.Changeset
  alias Tuist.Alerts
  alias Tuist.Alerts.AlertRule
  alias Tuist.Automations.Alerts.Alert
  alias Tuist.Automations.ProjectSignals
  alias Tuist.Repo

  defmodule State do
    @moduledoc false
    use Ecto.Schema

    @primary_key {:alert_id, UUIDv7, autogenerate: false}
    schema "automation_regression_states" do
      field :legacy_rule_id, UUIDv7
      field :generation, :integer, default: 0
      field :sequence, :integer, default: 0
      field :active, :boolean, default: false
      field :last_triggered_at, :utc_datetime
    end
  end

  def validate(changeset) do
    condition = changeset |> Changeset.apply_changes() |> condition()

    Enum.reduce(condition.errors, changeset, fn {field, {message, opts}}, acc ->
      Changeset.add_error(acc, :trigger_config, "#{field} #{message}", opts)
    end)
  end

  defp condition(alert) do
    config = alert.trigger_config || %{}
    keys = AlertRule.condition_keys(alert.monitor_type)

    if Enum.all?(Map.keys(config), &(&1 in keys)) do
      attrs = Map.put(config, "category", alert.monitor_type)
      AlertRule.condition_changeset(%AlertRule{project_id: alert.project_id}, attrs)
    else
      Changeset.add_error(Changeset.change(%AlertRule{}), :trigger_config, "contains unsupported fields")
    end
  end

  def migrated_state(rule, latest) do
    %State{legacy_rule_id: rule.id, last_triggered_at: latest && latest.inserted_at}
  end

  def migrated_condition(attrs, original) do
    # Compare typed inputs directly. Serializing both sides would hide a
    # filter accidentally omitted by condition_config/1.
    fields = Enum.map(AlertRule.condition_keys(attrs.monitor_type), &String.to_existing_atom/1)

    with {:ok, converted} <- Changeset.apply_action(condition(attrs), :validate),
         true <- converted.category == original.category and converted.project_id == original.project_id,
         true <- Map.take(converted, fields) == Map.take(original, fields) do
      {:ok, converted}
    else
      _ -> {:error, :invalid_condition}
    end
  end

  # Replay the same raw sample, not a second pair of moving windows. A skipped
  # legacy read cannot establish what a newly eligible rule would have seen.
  def shadow_decision(rule, state, now, sample) do
    cond do
      not trigger_due?(state, false, now) ->
        :cooldown

      sample == :skipped ->
        :unmeasured

      sample == :no_data ->
        :no_data

      true ->
        {_, values} = sample
        {status, _} = Alerts.compare(rule, values.current, values.previous)
        status
    end
  end

  def evaluate(%{enabled: false}), do: :ok

  def evaluate(alert) do
    with {:ok, rule} <- Changeset.apply_action(condition(alert), :validate) do
      # Query ClickHouse outside the transaction. An overlapping evaluation
      # that committed a transition invalidates this sample.
      snapshot = Repo.get(State, alert.id)

      case Alerts.measure(rule) do
        :no_data -> :ok
        result -> publish(alert, snapshot, rule, result)
      end
    end
  end

  defp publish(alert, snapshot, rule, result) do
    fn ->
      current = Repo.one(from(a in Alert, where: a.id == ^alert.id and a.enabled, lock: "FOR UPDATE"))
      state = snapshot || %State{alert_id: alert.id}

      if same_condition?(current, alert) and Repo.get(State, alert.id) == snapshot and owns_rule?(state) do
        transition(current, state, rule, result)
      end

      :ok
    end
    |> Repo.transaction()
    |> case do
      {:ok, :ok} -> :ok
      error -> error
    end
  end

  defp same_condition?(nil, _alert), do: false

  defp same_condition?(current, alert) do
    current.project_id == alert.project_id and current.monitor_type == alert.monitor_type and
      current.trigger_config == alert.trigger_config and Alert.event_generation(current) == Alert.event_generation(alert)
  end

  defp owns_rule?(%State{legacy_rule_id: nil}), do: true

  defp owns_rule?(state) do
    Repo.exists?(
      from(r in AlertRule, where: r.id == ^state.legacy_rule_id and r.migrated_automation_id == ^state.alert_id)
    )
  end

  defp transition(alert, state, rule, {status, values}) do
    now = DateTime.utc_now(:second)
    generation = Alert.event_generation(alert)
    active = state.active and state.generation == generation

    cond do
      status == :triggered and trigger_due?(state, active, now) and destination_available?(state, alert) ->
        deliver(alert, state, rule, values, :triggered)
        record_legacy_trigger(state, values)
        persist(state, generation, true, now)

      status == :healthy and active ->
        deliver(alert, state, rule, values, :recovered)
        persist(state, generation, false, state.last_triggered_at)

      true ->
        :ok
    end
  end

  defp trigger_due?(%State{legacy_rule_id: nil}, active, _now), do: not active
  defp trigger_due?(%State{last_triggered_at: nil}, _active, _now), do: true
  defp trigger_due?(state, _active, now), do: DateTime.diff(now, state.last_triggered_at, :hour) >= 24

  # Do not start the legacy cooldown for a disconnected bot. Credentials
  # themselves are still resolved by the notification worker at delivery time.
  defp destination_available?(%State{legacy_rule_id: nil}, _alert), do: true

  defp destination_available?(_state, %{trigger_actions: [%{"type" => "send_slack"} = action]} = alert) do
    is_binary(action["webhook_url_encrypted"]) or
      bot_available?(Repo.preload(alert, project: [account: :slack_installation]))
  end

  defp destination_available?(_state, _alert), do: true

  def bot_available?(%{project: %{account: %{slack_installation: %{access_token: token}}}}),
    do: is_binary(token) and token != ""

  def bot_available?(_), do: false

  defp persist(state, generation, active, last_triggered_at) do
    state
    |> Changeset.change(
      generation: generation,
      active: active,
      last_triggered_at: last_triggered_at,
      sequence: state.sequence + 1
    )
    |> Repo.insert_or_update!()
  end

  defp record_legacy_trigger(%State{legacy_rule_id: nil}, _values), do: :ok

  defp record_legacy_trigger(state, values) do
    {:ok, _} =
      Alerts.create_alert(%{
        alert_rule_id: state.legacy_rule_id,
        current_value: values.current,
        previous_value: values.previous
      })
  end

  defp deliver(alert, state, rule, values, phase) do
    data =
      Map.merge(AlertRule.condition_config(rule), %{
        "category" => alert.monitor_type,
        "current" => values.current,
        "previous" => values.previous,
        "deviation" => values.deviation
      })

    source_id = "regression:#{alert.id}:#{Alert.event_generation(alert)}:#{state.sequence + 1}:#{phase}"

    case ProjectSignals.deliver(alert, data, phase, source_id) do
      :ok -> :ok
      {:error, reason} -> Repo.rollback(reason)
    end
  end
end
