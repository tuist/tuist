defmodule Tuist.Repo.Migrations.CreateLeases do
  @moduledoc """
  `leases` holds the short-lived claims `Tuist.Leases` hands out: one row
  per key while a holder runs work that must not overlap across nodes
  (writing a project's coverage deltas, numbering its test evidence lines).
  A row whose `expires_at` passed belongs to nobody and is taken over.
  """
  use Ecto.Migration

  def change do
    create table(:leases, primary_key: false) do
      add :key, :text, primary_key: true
      add :holder, :uuid, null: false
      add :expires_at, :timestamptz, null: false
      add :acquired_at, :timestamptz, null: false
    end
  end
end
