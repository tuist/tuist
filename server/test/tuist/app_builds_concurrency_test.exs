defmodule Tuist.AppBuildsConcurrencyTest do
  use ExUnit.Case, async: false

  import Ecto.Query

  alias Ecto.Adapters.SQL.Sandbox
  alias Tuist.AppBuilds
  alias Tuist.AppBuilds.Preview
  alias Tuist.Repo
  alias TuistTestSupport.DatabaseRace
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.AppBuildsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  test "concurrent app completions preserve every supported platform" do
    :ok = Sandbox.checkout(Repo, sandbox: false)
    user = AccountsFixtures.user_fixture()
    project = ProjectsFixtures.project_fixture(account: user.account)
    preview = AppBuildsFixtures.preview_fixture(project: project, supported_platforms: [:ios])
    mac = AppBuildsFixtures.app_build_fixture(preview: preview, supported_platforms: [:macos])
    watch = AppBuildsFixtures.app_build_fixture(preview: preview, supported_platforms: [:watchos])

    try do
      DatabaseRace.run(
        fn -> Repo.one!(from(p in Preview, where: p.id == ^preview.id, lock: "FOR UPDATE")) end,
        [
          fn -> AppBuilds.update_preview_with_app_build(preview.id, mac) end,
          fn -> AppBuilds.update_preview_with_app_build(preview.id, watch) end
        ]
      )

      assert Enum.sort(Repo.reload!(preview).supported_platforms) == [:ios, :macos, :watchos]
    after
      Repo.delete!(project)
      Repo.delete!(user.account)
      Repo.delete!(user)
      Sandbox.checkin(Repo)
    end
  end
end
