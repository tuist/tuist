Code.require_file(
  Path.expand("../../../../priv/repo/migrations/20261202120000_delete_carried_test_impact_checkpoints.exs", __DIR__)
)

defmodule Tuist.Repo.Migrations.DeleteCarriedTestImpactCheckpointsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query

  alias Tuist.Repo
  alias Tuist.Repo.Migrations.DeleteCarriedTestImpactCheckpoints, as: Migration
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  test "deletes the carried checkpoints and their overlays, and keeps every other snapshot" do
    project = ProjectsFixtures.project_fixture()
    carried = insert(project, "checkpoint", carried_targets: ["AppTests\u001Fh1"])
    carried_overlay = insert(project, "overlay", checkpoint_id: carried)
    kept = insert(project, "checkpoint")
    kept_overlay = insert(project, "overlay", checkpoint_id: kept)

    # excellent_migrations:safety-assured-for-next-line operation_query
    Repo.query!(Migration.delete_statement())

    # excellent_migrations:safety-assured-for-next-line operation_all
    remaining = Repo.all(from(s in "test_impact_snapshots", where: s.project_id == ^project.id, select: s.id))

    assert Enum.sort(remaining) == Enum.sort([kept, kept_overlay])
    refute carried in remaining or carried_overlay in remaining
  end

  defp insert(project, kind, fields \\ []) do
    id = Ecto.UUID.bingenerate()
    now = DateTime.utc_now()

    # excellent_migrations:safety-assured-for-next-line operation_insert
    Repo.insert_all("test_impact_snapshots", [
      Map.merge(
        %{
          id: id,
          project_id: project.id,
          repository_id: 1,
          commit_sha: "sha",
          kind: kind,
          ran_at: now,
          expires_at: DateTime.add(now, 86_400),
          inserted_at: now
        },
        Map.new(fields)
      )
    ])

    id
  end
end
