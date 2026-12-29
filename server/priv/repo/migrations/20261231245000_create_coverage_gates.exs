defmodule Tuist.Repo.Migrations.CreateCoverageGates do
  @moduledoc """
  Coverage gates on pull requests (`Tuist.Tests.Coverage.Gates`):

  - `coverage_gate_policies`: whether a project's gate is on and who may
    accept a failed check, one row per project that configured it.
  - `coverage_gate_rules`: its rules, one over the project's total (an empty
    `module`) and one per module, whatever its case. A threshold is null when that level is off.
  - `coverage_gate_approvers`: the GitHub accounts that may accept under the
    `selected` approval policy.
  - `coverage_gate_checks`: the GitHub check run of each pull request head
    commit, when a rule was first decided on it (`evaluated_at`, what tells
    an account uses gates), and who accepted it. A new commit has a row of its
    own, so an acceptance never outlives the commit it was given for.
  """
  use Ecto.Migration

  def change do
    create table(:coverage_gate_policies, primary_key: false) do
      add :project_id, references(:projects, on_delete: :delete_all), primary_key: true
      add :enabled, :boolean, null: false, default: false
      add :approval_policy, :string, null: false, default: "everyone"

      timestamps(type: :timestamptz)
    end

    create table(:coverage_gate_rules, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :module, :citext, null: false, default: ""
      add :total_minimum_fail, :float
      add :total_minimum_warn, :float
      add :total_drop_fail, :float
      add :total_drop_warn, :float
      add :patch_minimum_fail, :float
      add :patch_minimum_warn, :float
      add :patch_minimum_lines, :integer, null: false, default: 0

      timestamps(type: :timestamptz)
    end

    # The tables are created empty here, so these cannot block application writes.
    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:coverage_gate_rules, [:project_id, :module])

    create table(:coverage_gate_approvers, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :github_handle, :string, null: false
      add :github_id, :string, null: false

      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:coverage_gate_approvers, [:project_id, :github_id])

    create table(:coverage_gate_checks, primary_key: false) do
      add :id, :uuid, primary_key: true
      add :project_id, references(:projects, on_delete: :delete_all), null: false
      add :head_sha, :string, null: false
      add :measured_sha, :string, null: false
      add :github_check_run_id, :bigint
      add :conclusion, :string
      add :evaluated_at, :timestamptz
      add :accepted_at, :timestamptz
      add :accepted_by_handle, :string
      add :accepted_by_user_id, references(:users, on_delete: :nilify_all)

      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:coverage_gate_checks, [:project_id, :head_sha])
  end
end
