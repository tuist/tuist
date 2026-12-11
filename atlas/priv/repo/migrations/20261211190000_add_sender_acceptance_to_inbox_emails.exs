defmodule Atlas.Repo.Migrations.AddSenderAcceptanceToInboxEmails do
  use Ecto.Migration

  # Inbox mail whose sender has no aligned DKIM signature is ignored. A staff
  # member can accept one from the Unverified inbox mail page; these columns
  # record who vouched for it so processing can skip sender authorization.
  def change do
    alter table(:inbox_emails) do
      add :sender_accepted_at, :utc_datetime
      add :sender_accepted_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
    end
  end
end
