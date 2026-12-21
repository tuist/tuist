defmodule LuftServer.Repo.Migrations.AllowSeveralAISubscriptions do
  use Ecto.Migration

  # A person may connect several subscriptions of one provider, each with an
  # optional name they choose and the account it signed in as (the ChatGPT
  # account's email), so they can tell them apart. Neither is a credential.
  def change do
    alter table(:ai_subscriptions) do
      add :name, :text
      add :account, :text
    end

    drop unique_index(:ai_subscriptions, [:user_sub, :provider])
    create index(:ai_subscriptions, [:user_sub, :provider])
  end
end
