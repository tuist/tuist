defmodule LuftServer.Repo.Migrations.IndexSessionsUserSub do
  use Ecto.Migration

  # Notifications look up every live session of a thread's owner by subject
  # (`LuftServer.Notifications.ThreadFinishedWorker`). `sessions` holds one row
  # per sign-in and is pruned at expiry, so a plain index build is brief.
  def change do
    create index(:sessions, [:user_sub])
  end
end
