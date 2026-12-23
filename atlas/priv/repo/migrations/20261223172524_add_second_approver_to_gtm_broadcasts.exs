defmodule Atlas.Repo.Migrations.AddSecondApproverToGtmBroadcasts do
  use Ecto.Migration

  def up do
    alter table(:gtm_broadcasts) do
      add :decided_by_id, references(:users, type: :binary_id, on_delete: :nilify_all)
      add :decided_at, :utc_datetime
    end

    drop constraint(:gtm_broadcasts, :gtm_broadcasts_status)

    create constraint(:gtm_broadcasts, :gtm_broadcasts_status,
             check:
               "status IN ('awaiting_approval', 'rejected', 'pending', 'sending', 'sent', 'failed')"
           )
  end

  def down do
    # The earlier release would send a `pending` broadcast, so undecided ones become `failed`
    # with no delivery left to resume.
    execute """
    UPDATE gtm_deliveries SET status = 'skipped', error = 'broadcast was never approved'
    WHERE broadcast_id IN (SELECT id FROM gtm_broadcasts WHERE status IN ('awaiting_approval', 'rejected'))
    """

    execute "UPDATE gtm_broadcasts SET status = 'failed' WHERE status IN ('awaiting_approval', 'rejected')"
    drop constraint(:gtm_broadcasts, :gtm_broadcasts_status)

    create constraint(:gtm_broadcasts, :gtm_broadcasts_status,
             check: "status IN ('pending', 'sending', 'sent', 'failed')"
           )

    alter table(:gtm_broadcasts) do
      remove :decided_by_id
      remove :decided_at
    end
  end
end
