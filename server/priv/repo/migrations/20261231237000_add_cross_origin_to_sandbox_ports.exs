defmodule Tuist.Repo.Migrations.AddCrossOriginToSandboxPorts do
  @moduledoc """
  `sandbox_ports.cross_origin`: while the exposure is public, the gateway
  serves requests from other origins, such as a desktop app's window, without
  Tuist credentials and with the guest application's own CORS headers.
  """
  use Ecto.Migration

  def change do
    alter table(:sandbox_ports) do
      # A constant default is metadata-only on PostgreSQL 11+: no table rewrite.
      # excellent_migrations:safety-assured-for-next-line column_added_with_default
      add :cross_origin, :boolean, null: false, default: false
    end
  end
end
