defmodule Tuist.Tests.Coverage.Gates.Rule do
  @moduledoc """
  A coverage gate rule (`Tuist.Tests.Coverage.Gates`) over the project's
  total or one module, which `module` names in any case (empty for the project). Each has
  at most one. A threshold is a percentage, or percentage points for a drop,
  and nil when that level is off, so a rule can warn at one value and fail at
  another. A rule without any would never check a thing, so it isn't valid.
  """
  use Ecto.Schema

  import Ecto.Changeset

  @thresholds [
    :total_minimum_fail,
    :total_minimum_warn,
    :total_drop_fail,
    :total_drop_warn,
    :patch_minimum_fail,
    :patch_minimum_warn
  ]

  @primary_key {:id, UUIDv7, autogenerate: true}
  schema "coverage_gate_rules" do
    field :module, :string, default: ""
    field :total_minimum_fail, :float
    field :total_minimum_warn, :float
    field :total_drop_fail, :float
    field :total_drop_warn, :float
    field :patch_minimum_fail, :float
    field :patch_minimum_warn, :float
    field :patch_minimum_lines, :integer, default: 0

    belongs_to :project, Tuist.Projects.Project, type: :integer

    timestamps(type: :utc_datetime)
  end

  def thresholds, do: @thresholds

  def changeset(rule, attrs) do
    changeset =
      rule
      |> cast(attrs, [:module, :patch_minimum_lines | @thresholds])
      |> update_change(:module, &String.trim(&1 || ""))
      |> validate_length(:module, max: 255)
      |> validate_required([:project_id, :patch_minimum_lines])
      |> validate_number(:patch_minimum_lines, greater_than_or_equal_to: 0, less_than_or_equal_to: 1_000_000)

    @thresholds
    |> Enum.reduce(changeset, fn field, changeset ->
      validate_number(changeset, field, greater_than_or_equal_to: 0, less_than_or_equal_to: 100)
    end)
    |> validate_order(:total_minimum_warn, :total_minimum_fail, &>=/2, "must be at or above the failing value")
    |> validate_order(:patch_minimum_warn, :patch_minimum_fail, &>=/2, "must be at or above the failing value")
    |> validate_order(:total_drop_warn, :total_drop_fail, &<=/2, "must be at or below the failing value")
    |> validate_any_threshold()
    |> foreign_key_constraint(:project_id)
    |> unique_constraint(:module, name: "coverage_gate_rules_project_id_module_index")
  end

  # A warning past the failing value could never show.
  defp validate_order(changeset, warn_field, fail_field, ordered?, message) do
    warn = get_field(changeset, warn_field)
    fail = get_field(changeset, fail_field)
    if warn && fail && not ordered?.(warn, fail), do: add_error(changeset, warn_field, message), else: changeset
  end

  defp validate_any_threshold(%{valid?: false} = changeset), do: changeset

  defp validate_any_threshold(changeset) do
    if Enum.all?(@thresholds, &is_nil(get_field(changeset, &1))),
      do: add_error(changeset, :thresholds, "needs at least one value"),
      else: changeset
  end
end
