defmodule Tuist.Repo.Migrations.AddGuestGrantToSandboxes do
  use Ecto.Migration

  def change do
    # The widest cache grant a member sandbox's guest may hold
    # (`Tuist.Sandboxes.CommandCredentials`): its creator's, or the first
    # guest actor's. NULL until a create or a guest action sets it.
    alter table(:sandboxes) do
      add :guest_grant, :map
    end
  end
end
