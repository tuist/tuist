Code.require_file(Path.expand("../../../../priv/repo/migrations/20261201160000_add_sandboxes_running_since.exs", __DIR__))

defmodule Tuist.Repo.Migrations.AddSandboxesRunningSinceTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Repo
  alias Tuist.Repo.Migrations.AddSandboxesRunningSince, as: Migration

  test "starts the clock of running sandboxes now and leaves the others without one" do
    running = sandbox_fixture(state: :running)
    paused = sandbox_fixture(state: :paused)
    before = DateTime.utc_now(:second)

    # excellent_migrations:safety-assured-for-next-line operation_query
    Repo.query!(Migration.backfill_statement())

    # excellent_migrations:safety-assured-for-next-line operation_reload
    assert %DateTime{} = since = Repo.reload!(running).running_since
    refute DateTime.before?(since, before)
    # excellent_migrations:safety-assured-for-next-line operation_reload
    assert is_nil(Repo.reload!(paused).running_since)
  end
end
