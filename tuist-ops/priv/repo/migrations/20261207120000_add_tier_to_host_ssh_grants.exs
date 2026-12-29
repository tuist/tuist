defmodule TuistOps.Repo.Migrations.AddTierToHostSshGrants do
  use Ecto.Migration

  # Which host user a grant's certificate reaches: `diag` (read-only
  # tuist-diag, every grant before this column) or `operator`
  # (tuist-ops-diag's VM experiments). See `TuistOps.HostSSH`.
  def change do
    alter table(:host_ssh_grants) do
      add :tier, :string, null: false, default: "diag"
    end
  end
end
