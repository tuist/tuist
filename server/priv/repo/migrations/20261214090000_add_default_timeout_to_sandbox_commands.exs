defmodule Tuist.Repo.Migrations.AddDefaultTimeoutToSandboxCommands do
  @moduledoc """
  `sandbox_commands.default_timeout`: whether a command was started without
  a timeout of its own. Extending the sandbox's lifetime pushes the deadline
  of these commands back to the new expiry (`Tuist.Sandboxes.extend/2`), so
  a long-running server such as serve-sim keeps running with its sandbox.
  Existing rows keep their deadlines.
  """
  use Ecto.Migration

  def change do
    alter table(:sandbox_commands) do
      add :default_timeout, :boolean, null: false, default: false
    end
  end
end
