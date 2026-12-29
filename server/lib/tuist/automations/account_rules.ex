defmodule Tuist.Automations.AccountRules do
  @moduledoc """
  Account-owned automation definitions. Spend is evaluated once per account;
  project signals have a separate alert for each project.
  """
  use Ecto.Schema

  import Ecto.Query

  alias Ecto.Changeset
  alias Tuist.Accounts.Account
  alias Tuist.Automations
  alias Tuist.Automations.Alerts.Alert
  alias Tuist.Automations.Alerts.Revision
  alias Tuist.Billing
  alias Tuist.Projects.Project
  alias Tuist.Repo

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "automation_account_rules" do
    field :account_id, :integer
    field :all_projects, :boolean
    field :spend_period_start, :utc_datetime
    field :spend_period_end, :utc_datetime
    field :pending_spend_period_start, :utc_datetime
    field :last_spend_period_start, :utc_datetime
    field :name, :string
    field :enabled, :boolean, default: true
    field :monitor_type, :string
    field :trigger_config, :map, default: %{}
    field :cadence, :string, default: "5m"
    field :trigger_actions, {:array, :map}, default: []
    field :recovery_enabled, :boolean, default: false
    field :recovery_config, :map, default: %{}
    field :recovery_actions, {:array, :map}, default: []
    has_many :alerts, Alert, foreign_key: :account_rule_id
    timestamps(type: :utc_datetime)
  end

  @fields ~w(name enabled monitor_type trigger_config cadence trigger_actions recovery_enabled recovery_config recovery_actions)a
  @existing_matches "apply_actions_to_existing_matches"

  def list(account_id) do
    Repo.all(
      from r in __MODULE__, where: r.account_id == ^account_id, order_by: [r.inserted_at, r.id], preload: [:alerts]
    )
  end

  def singletons(account_id) do
    Repo.all(
      from a in Alert,
        join: p in Project,
        on: p.id == a.project_id,
        where: p.account_id == ^account_id and is_nil(a.account_rule_id),
        order_by: [a.inserted_at, a.id]
    )
  end

  def with_project(account_id, project_id, operation) do
    Repo.transact(fn ->
      project =
        from p in Project, where: p.id == ^project_id and p.account_id == ^account_id, select: p.id, lock: "FOR SHARE"

      if Repo.one(project), do: operation.(), else: {:error, :not_found}
    end)
  end

  def create(account_id, targets, attrs, opts \\ []) do
    rule = %__MODULE__{account_id: account_id}
    rule = if targets == :account, do: initial_spend_period(rule), else: rule
    write(account_id, fn -> save(rule, [], targets, attrs, opts) end)
  end

  # A rule created in the last hour may not run until after renewal.
  defp initial_spend_period(rule) do
    account = %Account{id: rule.account_id}

    with true <- Billing.effective_plan(account) in [:pro, :enterprise],
         {start, finish} <- Billing.current_billing_period(account) do
      %{rule | spend_period_start: start, spend_period_end: finish}
    else
      _ -> rule
    end
  end

  def promote(account_id, %Alert{} = alert, targets, attrs, opts \\ []) do
    write(account_id, fn ->
      current =
        Repo.one(
          from a in Alert,
            join: p in Project,
            on: p.id == a.project_id,
            where: a.id == ^alert.id and is_nil(a.account_rule_id) and p.account_id == ^account_id,
            lock: fragment("FOR UPDATE OF ?", a)
        )

      if is_nil(current), do: Repo.rollback(:not_found)
      if targets != :all and not (is_list(targets) and current.project_id in targets), do: Repo.rollback(:invalid_targets)

      rule = struct!(%__MODULE__{account_id: account_id}, definition(current))
      save(rule, [current], targets, attrs, opts)
    end)
  end

  def update(%__MODULE__{} = rule, targets, attrs, opts \\ []) do
    write(rule.account_id, fn ->
      current = reload(rule)
      save(current, current.alerts, targets, attrs, opts)
    end)
  end

  def delete(%__MODULE__{} = rule) do
    write(rule.account_id, fn -> rule |> reload() |> Repo.delete!() end)
  end

  def lock_project_account(project_id) do
    Repo.one!(
      from a in Account,
        join: p in Project,
        on: p.account_id == a.id,
        where: p.id == ^project_id,
        select: a.id,
        lock: fragment("FOR NO KEY UPDATE OF ?", a)
    )
  end

  # The project insert/transfer trigger takes this same lock. Enumerate the
  # projects in a separate statement *after* acquiring it, so a concurrent
  # insert is either visible to us or will see the new rule when it commits.
  defp write(account_id, operation) do
    Repo.transaction(fn ->
      Repo.one(from a in Account, where: a.id == ^account_id, select: a.id, lock: "FOR NO KEY UPDATE") ||
        Repo.rollback(:not_found)

      operation.()
    end)
  end

  defp reload(rule) do
    current = Repo.get_by(__MODULE__, id: rule.id, account_id: rule.account_id) || Repo.rollback(:not_found)

    alerts =
      Repo.all(from a in Alert, where: a.account_rule_id == ^current.id, order_by: a.project_id, lock: "FOR UPDATE")

    # A stale toggle must not silently undo another administrator's scope change.
    if current.all_projects != rule.all_projects or definition(current) != definition(rule) or
         (not current.all_projects and
            Enum.map(alerts, & &1.project_id) != Enum.sort(Enum.map(rule.alerts, & &1.project_id))) do
      Repo.rollback(:conflict)
    end

    %{current | alerts: alerts}
  end

  defp save(rule, alerts, targets, attrs, opts) do
    account_rule? = rule.monitor_type == "spend"
    if rule.id && account_rule? != (targets == :account), do: Repo.rollback(:invalid_targets)

    ids = project_ids(rule.account_id, targets)
    # A scope change is an edit, even when the only definition change is disabling the rule.
    same_scope? = rule.all_projects == (targets == :all) and ids == Enum.map(alerts, & &1.project_id)
    template = struct!(%Alert{id: if(same_scope?, do: rule.id)}, definition(rule))

    changeset =
      template |> Alert.definition_changeset(attrs, rule.account_id, targets) |> Changeset.validate_required(@fields)

    case Changeset.apply_action(changeset, :validate) do
      {:error, reason} ->
        Repo.rollback(reason)

      {:ok, validated} ->
        values = definition(validated)
        rule = rule |> Changeset.change(Map.put(values, :all_projects, targets == :all)) |> Repo.insert_or_update!()
        bindings = Map.new(alerts, &{&1.project_id, &1})
        removed = Map.keys(bindings) -- ids

        if removed != [],
          do: Repo.delete_all(from a in Alert, where: a.account_rule_id == ^rule.id and a.project_id in ^removed)

        # A one-time opt-in goes only to the alerts targeted by this save.
        attrs = Map.put(values, :trigger_config, validated.trigger_config)
        alerts = ids |> Enum.chunk_every(500) |> Enum.flat_map(&bind(rule.id, &1, bindings, attrs, opts))
        %{rule | alerts: alerts}
    end
  end

  defp definition(source) do
    source |> Map.take(@fields) |> Map.update!(:trigger_config, &Map.delete(&1, @existing_matches))
  end

  defp project_ids(_account_id, :account), do: []

  defp project_ids(account_id, targets) do
    # A transfer may already hold the project row while its trigger waits for
    # our account lock. Abort this save instead of waiting in the reverse order.
    projects =
      from p in Project, where: p.account_id == ^account_id, order_by: p.id, select: p.id, lock: "FOR KEY SHARE NOWAIT"

    cond do
      targets == :all ->
        Repo.all(projects)

      is_list(targets) and targets != [] and Enum.all?(targets, &(&1 in 1..9_223_372_036_854_775_807)) ->
        ids = Repo.all(from p in projects, where: p.id in ^targets)
        if length(ids) != length(Enum.uniq(targets)), do: Repo.rollback(:invalid_targets)
        ids

      true ->
        Repo.rollback(:invalid_targets)
    end
  rescue
    error in Postgrex.Error ->
      if match?(%{code: :lock_not_available}, error.postgres),
        do: Repo.rollback(:conflict),
        else: reraise(error, __STACKTRACE__)
  end

  # The definition (including webhook ownership) was validated once under the
  # account lock. Baselines and pending requests still belong to each binding.
  defp bind(rule_id, ids, bindings, attrs, opts) do
    now = DateTime.utc_now(:second)

    rows =
      for id <- ids do
        case bindings[id] do
          nil ->
            struct!(%Alert{project_id: id, account_rule_id: rule_id, inserted_at: now}, attrs)

          alert ->
            {values, generations} = Automations.prepare_alert_update(alert, attrs)
            struct!(%{alert | account_rule_id: rule_id}, Map.merge(values, generations))
        end
      end

    changed =
      for row <- rows, row != bindings[row.project_id] do
        Map.take(%{row | updated_at: now, id: row.id || UUIDv7.generate()}, Alert.__schema__(:fields))
      end

    {_, saved} =
      Repo.insert_all(Alert, changed,
        conflict_target: :id,
        on_conflict:
          {:replace,
           @fields ++ [:account_rule_id, :updated_at, :baseline_generation, :baseline_established_at, :event_generation]},
        returning: true
      )

    reset_ids =
      for alert <- saved,
          previous = bindings[alert.project_id],
          alert.baseline_generation != previous.baseline_generation,
          do: alert.id

    if reset_ids != [], do: Automations.discard_superseded_baseline_results(reset_ids)

    insert_revisions(saved, bindings, opts, now)
    updated = Map.new(saved, &{&1.project_id, &1})
    Enum.map(ids, &(updated[&1] || bindings[&1]))
  end

  defp insert_revisions(saved, bindings, opts, now) do
    revisions =
      for alert <- saved,
          revision = Automations.alert_revision_attrs(bindings[alert.project_id], alert, opts) do
        Map.merge(revision, %{id: UUIDv7.generate(), inserted_at: now, recorded_at: DateTime.utc_now()})
      end

    Repo.insert_all(Revision, revisions)
  rescue
    error in Postgrex.Error ->
      if error.postgres.code == :foreign_key_violation, do: Repo.rollback(:revision), else: reraise(error, __STACKTRACE__)
  end
end
