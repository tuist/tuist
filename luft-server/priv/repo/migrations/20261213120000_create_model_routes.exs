defmodule LuftServer.Repo.Migrations.CreateModelRoutes do
  use Ecto.Migration

  # A person's model routing: for each route (threads, Home briefing), the AI
  # subscription that pays, the model and the reasoning effort. A null column
  # follows Luft's default. Threads keep the effort and subscription they
  # started with, so changing a route never changes a thread in progress.
  def change do
    create table(:model_routes, primary_key: false) do
      add :user_sub, :text, null: false, primary_key: true
      add :route, :text, null: false, primary_key: true
      add :subscription_id, :binary_id
      add :model, :text
      add :reasoning_effort, :text

      timestamps(type: :timestamptz)
    end

    alter table(:threads) do
      add :subscription_id, :binary_id
      add :reasoning_effort, :text
    end
  end
end
