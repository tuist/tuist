defmodule Tuist.Automations.ActionExecutor do
  @moduledoc """
  Dispatches automation actions to their handlers.

  Actions receive an `entity` map with `:type` and `:id` keys,
  e.g. `%{type: :test_case, id: "uuid"}`. This abstraction allows
  the automation engine to operate on different entity types in the
  future (builds, bundles, etc.) without changing the dispatch layer.

  When the entity is a `:test_case`, all attribute-mutating actions in the
  list (`add_label`/`remove_label` for the `flaky` label and `change_state`)
  are coalesced into a single `Tests.update_test_case/2` call. Each call
  re-inserts the full row by reading from ClickHouse first, so dispatching
  them sequentially could revert earlier writes when the read had not yet
  observed them.
  """
  alias Tuist.Automations.Actions.SendEmailAction
  alias Tuist.Automations.Actions.SendSlackAction
  alias Tuist.Automations.Actions.SendWebhookAction
  alias Tuist.Tests

  require Logger

  @doc """
  Runs `actions` for `entity`. `phase` is `:triggered` for trigger actions and
  `:recovered` for recovery actions; webhook actions send it as the event type.
  """
  def execute_actions(actions, automation, entity, phase \\ :triggered)

  def execute_actions([], _automation, _entity, _phase), do: :ok

  def execute_actions(actions, automation, entity, phase) when is_list(actions) do
    {merged_attrs, remaining_actions} = partition_actions(actions, entity)

    with :ok <- apply_merged_attrs(entity, merged_attrs, automation) do
      run_remaining(remaining_actions, automation, entity, phase)
    end
  end

  defp partition_actions(actions, %{type: :test_case}) do
    actions
    |> Enum.reduce({%{}, []}, fn action, {attrs, others} ->
      case test_case_attr_change(action) do
        {key, value} -> {Map.put(attrs, key, value), others}
        :pass -> {attrs, [action | others]}
      end
    end)
    |> then(fn {attrs, others} -> {attrs, Enum.reverse(others)} end)
  end

  defp partition_actions(actions, _entity), do: {%{}, actions}

  defp test_case_attr_change(%{"type" => "add_label", "label" => "flaky"}), do: {:is_flaky, true}
  defp test_case_attr_change(%{"type" => "remove_label", "label" => "flaky"}), do: {:is_flaky, false}
  defp test_case_attr_change(%{"type" => "change_state", "state" => state}), do: {:state, state}
  defp test_case_attr_change(_), do: :pass

  defp apply_merged_attrs(_entity, attrs, _automation) when map_size(attrs) == 0, do: :ok

  defp apply_merged_attrs(%{type: :test_case, id: id} = entity, attrs, automation) do
    # `alert_id` attributes the resulting test_case_event to the firing
    # automation. Production callers always pass an `Alert` (which has
    # `:id`), but tests/legacy paths sometimes pass a bare map without
    # one — fall back to `nil` rather than raising `KeyError`.
    case Tests.update_test_case(id, attrs, alert_id: Map.get(automation, :id)) do
      {:ok, _} ->
        :ok

      {:error, reason} ->
        Logger.warning("Automation test_case attribute update failed for #{entity.type} #{entity.id}: #{inspect(reason)}")

        {:error, reason}
    end
  end

  defp run_remaining(actions, automation, entity, phase) do
    initial = if entity.type == :spend, do: {:ok, :skipped}, else: :ok

    Enum.reduce_while(actions, initial, fn action, result ->
      case execute_action(action, automation, entity, phase) do
        {:ok, :skipped} ->
          {:cont, result}

        :ok ->
          {:cont, :ok}

        {:error, reason} ->
          Logger.warning("Automation action #{action["type"]} failed for #{entity.type} #{entity.id}: #{inspect(reason)}")

          {:halt, {:error, reason}}
      end
    end)
  end

  defp execute_action(%{"type" => "send_email"} = action, automation, entity, phase) do
    SendEmailAction.execute(automation, entity, action, phase)
  end

  defp execute_action(%{"type" => "send_slack"} = action, automation, entity, phase) do
    SendSlackAction.execute(automation, entity, action, phase)
  end

  defp execute_action(%{"type" => "send_webhook"} = action, automation, entity, phase) do
    SendWebhookAction.execute(automation, entity, action, phase)
  end

  defp execute_action(%{"type" => type}, _automation, _entity, _phase) when type in ["add_label", "remove_label"] do
    :ok
  end

  defp execute_action(unknown_action, _automation, _entity, _phase) do
    Logger.warning("Unknown automation action type: #{inspect(unknown_action)}")
    :ok
  end
end
