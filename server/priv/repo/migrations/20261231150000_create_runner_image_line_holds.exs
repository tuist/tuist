defmodule Tuist.Repo.Migrations.CreateRunnerImageLineHolds do
  @moduledoc """
  Operator holds on runner image lines (`Tuist.Runners.LineHolds`): a line
  held on `image` runs it until an operator lifts the hold, and no release
  moves it meanwhile. A hold on an image the line does not run yet is a
  rollback: the line's hosts stage `image` first, and the line switches to it
  at `switched_at`. `previous_image` is what the line ran when the hold was
  placed, and `immediate` a rollback that switched without waiting for the
  hosts. `upcoming_written_at` is when the server first saw the line's
  upcoming image name `image`, and `upcoming_lost_at` when a release run
  wrote another image over it, after which the server stops writing the key.
  At most one hold per line is in force (lifted_at IS NULL).
  """
  use Ecto.Migration

  def change do
    create table(:runner_image_line_holds, primary_key: false) do
      add :id, :binary_id, primary_key: true
      add :line, :string, null: false
      add :image, :string, null: false
      add :previous_image, :string
      add :immediate, :boolean, null: false, default: false
      add :reason, :text, null: false
      add :held_by, :string, null: false
      add :hosts_holding, :integer
      add :hosts_serving, :integer
      add :upcoming_written_at, :timestamptz
      add :upcoming_lost_at, :timestamptz
      add :switched_at, :timestamptz
      add :lifted_at, :timestamptz
      add :lifted_by, :string
      add :lift_reason, :text

      timestamps(type: :timestamptz)
    end

    # excellent_migrations:safety-assured-for-next-line index_not_concurrently
    create unique_index(:runner_image_line_holds, [:line],
             name: :runner_image_line_holds_one_in_force_index,
             where: "lifted_at IS NULL"
           )
  end
end
