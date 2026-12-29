Code.require_file(
  Path.expand("../../../../priv/repo/migrations/20261222100000_strip_credentials_from_stored_git_remotes.exs", __DIR__)
)

defmodule Tuist.Repo.Migrations.StripCredentialsFromStoredGitRemotesTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Ecto.Query

  alias Tuist.GitHistory
  alias Tuist.GitHistory.Repository
  alias Tuist.Repo
  alias Tuist.Repo.Migrations.StripCredentialsFromStoredGitRemotes, as: Migration
  alias Tuist.Snapshots
  alias Tuist.Snapshots.Build
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @hash String.duplicate("ab", 32)

  describe "strip_snapshot_build_remotes!/1" do
    test "removes the userinfo of http remotes and leaves the others as they were" do
      project = ProjectsFixtures.project_fixture()

      remotes = %{
        "https://x-access-token:ghs_secret@github.com/tuist/tuist.git" => "https://github.com/tuist/tuist.git",
        "HTTPS::https://oauth2:p@ss@gitlab.com:8443/group/repo" => "HTTPS::https://gitlab.com:8443/group/repo",
        "ftps::ftps://u:t@ftp.example.com/repo.git" => "ftps::ftps://ftp.example.com/repo.git",
        "https://github.com/user@example.com/repo.git" => "https://github.com/user@example.com/repo.git",
        "git@github.com:tuist/tuist.git" => "git@github.com:tuist/tuist.git",
        "ssh://git@github.com/tuist/tuist.git" => "ssh://git@github.com/tuist/tuist.git"
      }

      ids =
        Map.new(remotes, fn {remote, _} ->
          {:ok, build, _} =
            Snapshots.create_build(project, %{set_name: "phone", git_remote_url_origin: remote}, [
              %{name: "a.png", content_hash: @hash}
            ])

          {remote, build.id}
        end)

      Migration.strip_snapshot_build_remotes!(Repo)

      for {remote, expected} <- remotes do
        assert Repo.get!(Build, ids[remote]).git_remote_url_origin == expected
      end
    end
  end

  describe "strip_repository_keys!/1" do
    test "gives the newest repository of a helper remote the key its stripped remote has" do
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      older = insert_repository(account, "https::https://u:older@github.com/tuist/tuist.git")
      newer = insert_repository(account, "https::https://u:newer@github.com/tuist/tuist.git")
      ftps = insert_repository(account, "ftps::ftps://u:t@ftp.example.com/repo.git")

      Migration.strip_repository_keys!(Repo)

      clean = GitHistory.repository_key("https::https://github.com/tuist/tuist.git")
      assert Repo.get!(Repository, newer).key == clean
      assert Repo.get!(Repository, older).key == "#{clean}#redacted-#{older}"
      assert GitHistory.existing_repository_id(account.id, "https::https://github.com/tuist/tuist.git") == newer
      assert Repo.get!(Repository, ftps).key == GitHistory.repository_key("ftps::ftps://ftp.example.com/repo.git")
    end

    test "gives each account its own repository of the same remote the stripped key" do
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      other = AccountsFixtures.user_fixture(preload: [:account]).account
      ours = insert_repository(account, "https::https://u:ours@github.com/tuist/tuist.git")
      theirs = insert_repository(other, "https::https://u:theirs@github.com/tuist/tuist.git")

      Migration.strip_repository_keys!(Repo)

      clean = GitHistory.repository_key("https::https://github.com/tuist/tuist.git")
      assert Repo.get!(Repository, ours).key == clean
      assert Repo.get!(Repository, theirs).key == clean
    end

    test "keeps a repository that already holds the stripped key" do
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      dirty = insert_repository(account, "https::https://u:token@github.com/tuist/tuist.git")
      clean = GitHistory.repository_id(account.id, "https::https://github.com/tuist/tuist.git")
      clean_key = GitHistory.repository_key("https::https://github.com/tuist/tuist.git")

      Migration.strip_repository_keys!(Repo)

      assert Repo.get!(Repository, clean).key == clean_key
      assert Repo.get!(Repository, dirty).key == "#{clean_key}#redacted-#{dirty}"
    end

    test "leaves every other key, and other accounts' keys, as they were" do
      account = AccountsFixtures.user_fixture(preload: [:account]).account
      other = AccountsFixtures.user_fixture(preload: [:account]).account
      plain = GitHistory.repository_id(account.id, "https://u:token@github.com/tuist/tuist.git")
      helper = GitHistory.repository_id(account.id, "codecommit::us-east-1://profile@repo")
      in_path = insert_repository(account, "https::https://github.com/user@example.com/repo.git")
      theirs = insert_repository(other, "https::https://u:token@github.com/tuist/tuist.git")
      keys_before = keys([plain, helper, in_path])

      Migration.strip_repository_keys!(Repo)
      Migration.strip_repository_keys!(Repo)

      assert keys([plain, helper, in_path]) == keys_before
      assert Repo.get!(Repository, theirs).key == GitHistory.repository_key("https::https://github.com/tuist/tuist.git")
    end
  end

  # Inserted directly, as servers before the fix did: `repository_id/2` would
  # now be handed a stripped remote.
  defp insert_repository(account, remote) do
    now = DateTime.truncate(DateTime.utc_now(), :second)
    key = GitHistory.repository_key(remote)
    assert key =~ "@"

    {1, [%{id: id}]} =
      Repo.insert_all(Repository, [%{account_id: account.id, key: key, inserted_at: now, updated_at: now}],
        returning: [:id]
      )

    id
  end

  defp keys(ids), do: Repo.all(from(r in Repository, where: r.id in ^ids, select: {r.id, r.key}, order_by: r.id))
end
