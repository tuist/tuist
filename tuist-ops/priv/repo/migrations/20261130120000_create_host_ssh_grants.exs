defmodule TuistOps.Repo.Migrations.CreateHostSshGrants do
  use Ecto.Migration

  # SSH certificates issued to Amp orb threads for macOS hosts after a
  # person approved the call in Atlas (`TuistOps.HostSSH`). Each row is
  # the audit record and what the kube-impersonator's tunnel checks.
  def change do
    create table(:host_ssh_grants) do
      add :approver_email, :string, null: false
      add :orb_thread_id, :string, null: false
      add :env, :string, null: false
      add :machine, :string, null: false
      add :intent, :text, null: false
      add :atlas_approval_id, :string, null: false
      add :public_key_fingerprint, :string, null: false
      add :serial, :bigint, null: false
      add :key_id, :text, null: false
      add :expires_at, :utc_datetime, null: false

      timestamps(type: :utc_datetime)
    end

    create unique_index(:host_ssh_grants, [:atlas_approval_id])
    create index(:host_ssh_grants, [:orb_thread_id, :machine, :env, :expires_at])
  end
end
