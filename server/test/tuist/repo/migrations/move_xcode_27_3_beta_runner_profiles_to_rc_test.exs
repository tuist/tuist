Code.require_file(
  Path.expand(
    "../../../../priv/repo/migrations/20261208120000_move_xcode_27_3_beta_runner_profiles_to_rc.exs",
    __DIR__
  )
)

defmodule Tuist.Repo.Migrations.MoveXcode273BetaRunnerProfilesToRcTest do
  use TuistTestSupport.Cases.DataCase, async: true

  alias Tuist.Repo.Migrations.MoveXcode273BetaRunnerProfilesToRc
  alias Tuist.Runners.Profile
  alias TuistTestSupport.Fixtures.AccountsFixtures

  test "moves beta profiles to the RC, keeping their identity, shape and cache writer policy" do
    account = AccountsFixtures.account_fixture()
    other_account = AccountsFixtures.account_fixture()

    profiles = [
      profile(account,
        protected: true,
        cache_writer_default_branch: false,
        cache_writer_branches: ["release/*"]
      ),
      profile(other_account, vcpus: 12, memory_gb: 28)
    ]

    untouched =
      for attrs <- [
            [xcode_version: "27.3-rc"],
            [xcode_version: "27.2"],
            [xcode_version: "27.3-beta-2"],
            [xcode_version: "27.2-beta"],
            [platform: :linux]
          ],
          do: profile(account, attrs)

    assert %{num_rows: 2} = migrate()

    for original <- profiles do
      migrated = reload(original)
      assert migrated.xcode_version == "27.3-rc"
      assert DateTime.after?(migrated.updated_at, original.updated_at)

      assert Map.drop(Map.from_struct(original), [:xcode_version, :updated_at]) ==
               Map.drop(Map.from_struct(migrated), [:xcode_version, :updated_at])
    end

    for original <- untouched, do: assert(reload(original) == original)
  end

  test "reconciliation catches a beta profile saved after the migration" do
    account = AccountsFixtures.account_fixture()
    original = profile(account)

    assert %{num_rows: 1} = migrate()
    late = profile(account)
    assert %{num_rows: 1} = migrate()
    assert %{num_rows: 0} = migrate()

    assert reload(original).xcode_version == "27.3-rc"
    assert reload(late).xcode_version == "27.3-rc"
  end

  test "rollback does not restore the retired beta channel" do
    assert :ok = MoveXcode273BetaRunnerProfilesToRc.down()
  end

  defp profile(account, attrs \\ []) do
    attrs =
      Map.merge(
        %{
          account_id: account.id,
          name: "retire-#{System.unique_integer([:positive])}",
          platform: :macos,
          xcode_version: "27.3-beta",
          vcpus: 6,
          memory_gb: 14,
          updated_at: ~U[2026-12-01 00:00:00Z]
        },
        Map.new(attrs)
      )

    # excellent_migrations:safety-assured-for-next-line operation_insert
    Repo.insert!(struct!(Profile, attrs))
  end

  # excellent_migrations:safety-assured-for-next-line operation_query
  defp migrate, do: Repo.query!(MoveXcode273BetaRunnerProfilesToRc.profile_statement())

  # excellent_migrations:safety-assured-for-next-line operation_get
  defp reload(profile), do: Repo.get!(Profile, profile.id)
end
