defmodule Tuist.Repo.Migrations.AddOsVersionToSandboxAgentEnvironments do
  use Ecto.Migration

  def change do
    # The macOS release a repository's `tuist.toml` pins for its Macs
    # (`[sandbox.macos] os`), next to `xcode_version`, on its
    # `repository_setup` row (`Tuist.Sandboxes.RepositorySetups`). NULL on
    # every other row and without a pin.
    alter table(:sandbox_agent_environments) do
      add :os_version, :string
    end
  end
end
