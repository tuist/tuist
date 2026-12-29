defmodule Symptoms.Repo.Migrations.CreateHistoryReads do
  @moduledoc false
  use Ecto.Migration

  def change do
    create table(:history_reads, primary_key: false) do
      add :source, :text, primary_key: true
      add :query, :text, primary_key: true
      add :data, :binary, null: false
      add :read_at, :utc_datetime_usec, null: false
    end
  end
end
