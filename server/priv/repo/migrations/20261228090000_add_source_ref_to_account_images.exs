defmodule Tuist.Repo.Migrations.AddSourceRefToAccountImages do
  use Ecto.Migration

  # The tag an image's digest-pinned source was resolved from, so an update
  # can resolve it again. Null for images registered by digest.
  def change do
    alter table(:account_images) do
      add :source_ref, :string, size: 512
    end
  end
end
