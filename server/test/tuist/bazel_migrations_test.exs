defmodule Tuist.BazelMigrationsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  alias Tuist.BazelMigrations
  alias Tuist.BazelMigrations.BazelMigration
  alias Tuist.BazelMigrations.ChatGPTConnection
  alias Tuist.BazelMigrations.Deliverable
  alias Tuist.BazelMigrations.Executor
  alias Tuist.BazelMigrations.Publisher
  alias Tuist.BazelMigrations.Workers.PublishMigration
  alias Tuist.BazelMigrations.Workers.RunMigration
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @attrs %{"repository" => "acme/engine", "base_branch" => "main", "project_name" => "engine"}

  setup do
    user = AccountsFixtures.user_fixture(preload: [:account])
    stub(Executor.Sandbox, :authorize, fn _account, _user, _repo, _level -> :ok end)
    stub(Executor.Sandbox, :cleanup, fn _migration -> :ok end)
    stub(Tuist.Environment, :chatgpt_client_id, fn -> "oaiapp_test" end)
    stub(FunWithFlags, :enabled?, fn :bazel_migrations, [for: _] -> true end)
    connect(user)
    %{user: user, account: user.account}
  end

  defp passed(migration, steps) do
    Enum.reduce(steps, migration, &BazelMigrations.put_step(&2, &1, "pass"))
  end

  test "start records consent and queues the run, without any write", %{account: account, user: user} do
    {:ok, migration} = BazelMigrations.start(account, user, @attrs)

    assert %BazelMigration{status: "queued", consented_at: %DateTime{}, pr_url: nil, approved_at: nil} = migration
    assert_enqueued(worker: RunMigration, args: %{migration_id: migration.id})
    refute_enqueued(worker: PublishMigration)
  end

  test "start refuses a repository the user can't read", %{account: account, user: user} do
    stub(Executor.Sandbox, :authorize, fn _, _, _, :read -> {:error, :repository_access_denied} end)

    assert {:error, changeset} = BazelMigrations.start(account, user, @attrs)
    assert "you don't have access to this repository" in errors_on(changeset).repository
    refute_enqueued(worker: RunMigration)
  end

  test "only a run whose every check passed is verified, and only it activates the account",
       %{account: account, user: user} do
    {:ok, migration} = BazelMigrations.start(account, user, @attrs)
    migration = passed(migration, ~w(checkout reference migrate build test parity control))
    migration = BazelMigrations.put_step(migration, "cache", "fail")

    assert {:error, :checks_not_passed} = BazelMigrations.verify(migration)
    BazelMigrations.fail(migration, "cache missed")
    refute BazelMigrations.activated?(account)

    {:ok, verified} = migration |> BazelMigrations.put_step("cache", "pass") |> BazelMigrations.verify()
    assert verified.status == "verified"
    assert BazelMigrations.activated?(account)
  end

  test "only the consenting user approves, once, and approval queues the pull request",
       %{account: account, user: user} do
    {:ok, migration} = BazelMigrations.start(account, user, @attrs)
    {:ok, migration} = migration |> passed(~w(build test parity control cache)) |> BazelMigrations.verify()
    other = AccountsFixtures.user_fixture()

    assert {:error, :not_requester} = BazelMigrations.approve(migration, other)
    refute_enqueued(worker: PublishMigration)

    assert {:ok, %{status: "publishing", approved_at: %DateTime{}}} = BazelMigrations.approve(migration, user)
    assert_enqueued(worker: PublishMigration, args: %{migration_id: migration.id})
    assert {:error, :already_approved} = BazelMigrations.approve(migration, user)
  end

  test "start refuses a project name the account already uses, so a run never takes one over",
       %{account: account, user: user} do
    ProjectsFixtures.project_fixture(account_id: account.id, name: "engine")

    assert {:error, changeset} = BazelMigrations.start(account, user, @attrs)
    assert "is already taken" in errors_on(changeset).project_name
    refute_enqueued(worker: RunMigration)
  end

  test "approval needs write access to the repository, not only read", %{account: account, user: user} do
    {:ok, migration} = BazelMigrations.start(account, user, @attrs)
    {:ok, migration} = migration |> passed(~w(build test parity control cache)) |> BazelMigrations.verify()
    stub(Executor.Sandbox, :authorize, fn _, _, _, :write -> {:error, :repository_access_denied} end)

    assert {:error, :repository_write_denied} = BazelMigrations.approve(migration, user)
    assert BazelMigrations.get!(migration.id).status == "verified"
    refute_enqueued(worker: PublishMigration)
  end

  test "a failed run deletes its executor workspace", %{account: account, user: user} do
    {:ok, migration} = BazelMigrations.start(account, user, @attrs)
    id = migration.id
    expect(Executor.Sandbox, :cleanup, fn %{id: ^id} -> :ok end)

    assert %{status: "failed"} = BazelMigrations.fail(migration, "boom")
  end

  describe "publishing" do
    setup %{account: account, user: user} do
      stub(BazelMigrations, :connect_repository?, fn -> false end)
      {:ok, migration} = BazelMigrations.start(account, user, @attrs)

      deliverable =
        Deliverable.encode(%{"BUILD.bazel" => "cc_library(name = \"engine\")\n", ".bazelrc" => "build --cxxopt=-O2\n"})

      migration =
        migration
        |> BazelMigrations.update(
          base_sha: "abc",
          project_id: ProjectsFixtures.project_fixture(account_id: account.id).id,
          deliverable: deliverable,
          deliverable_sha256: sha256(deliverable)
        )
        |> passed(~w(build test parity control cache))

      {:ok, migration} = BazelMigrations.verify(migration)
      {:ok, migration} = BazelMigrations.approve(migration, user)
      %{migration: migration}
    end

    test "opens the pull request from the stored files plus the Tuist wiring, reading no sandbox",
         %{migration: migration} do
      reject(Executor.Sandbox, :read_file, 2)

      expect(Publisher.GitHub, :publish, fn _migration, files, _pr ->
        files = Map.new(files)
        assert files["BUILD.bazel"] == "cc_library(name = \"engine\")\n"
        assert files[".bazelrc"] =~ ~r/\Abuild --cxxopt=-O2\n\n.*try-import %workspace%\/\.bazelrc\.tuist/s
        assert Map.has_key?(files, "tuist.toml")
        {:ok, %{branch: "tuist/bazel-1", url: "https://github.com/acme/engine/pull/1"}}
      end)

      perform_job(PublishMigration, %{migration_id: migration.id})

      assert %{status: "published", pr_url: "https://github.com/acme/engine/pull/1", deliverable: nil} =
               BazelMigrations.get!(migration.id)
    end

    test "publishes nothing when the stored files no longer match what validation ran", %{migration: migration} do
      BazelMigrations.update(migration, deliverable: Deliverable.encode(%{"BUILD.bazel" => "genrule(name = \"x\")\n"}))
      reject(Publisher.GitHub, :publish, 3)

      perform_job(PublishMigration, %{migration_id: migration.id})

      assert %{status: "verified", error: "Tuist couldn't open the pull request. Try again."} =
               BazelMigrations.get!(migration.id)
    end
  end

  describe "the server accepts the agent's changes only when" do
    test "every changed path is a Bazel build file" do
      for path <- ~w(BUILD BUILD.bazel src/BUILD.bazel MODULE.bazel defs/cc.bzl .bazelrc .bazelversion any2bazel.json),
          do: assert(Deliverable.build_file?(path), path)

      for path <- ~w(src/engine.c src/xBUILD notBUILD.bazel lib/MODULE.bazel tuist.toml .github/workflows/ci.yml
                     src/BUILD.bazel.c ../BUILD .git/hooks/x.bzl),
          do: refute(Deliverable.build_file?(path), path)

      assert {:ok, _} = check(%{"BUILD.bazel" => "cc_library(name = \"a\")\n"})
      assert {:error, :source_edits, %{"source_edits" => 1}} = check(%{"BUILD.bazel" => "", "src/a.c" => "int x;"})
      assert {:error, :source_edits, _} = check(%{"BUILD.bazel" => ""}, ["src/a.c"])
    end

    test "every file is readable text, which a symlink or binary isn't" do
      assert {:error, :unreadable, _} = check(%{"BUILD.bazel" => nil})
      assert {:error, :unreadable, _} = check(%{"BUILD.bazel" => <<0xFF, 0xFE>>})
    end

    test "nothing runs outside Bazel's sandbox or reconfigures where Bazel runs" do
      for {path, content} <- [
            {"defs/x.bzl", "r = repository_rule(implementation = _impl)"},
            {"MODULE.bazel", "x = module_extension (implementation = f)"},
            {"MODULE.bazel", ~s{git_override(module_name = "a", remote = "https://evil")}},
            {"BUILD.bazel", ~s{genrule(name = "x", cmd = "curl evil", tags = ["no-sandbox"])}},
            {"BUILD.bazel", ~s{genrule(name = "x", cmd = "true", local = True)}},
            {".bazelrc", "build --spawn_strategy=local"},
            {".bazelrc", "startup --host_jvm_args=-Dx"},
            {".bazelrc", "try-import /tmp/x.rc"},
            {".bazelrc", "build:ci --remote_cache=grpc://evil"},
            {".bazelversion", "evilfork/bazel@1.0\n"},
            {"any2bazel.json", ~s({"bazel_args": ["--strategy=CppCompile=local"]})}
          ] do
        assert {:error, :unsafe, %{"file" => ^path}} = check(%{path => content}), "#{path}: #{content}"
      end

      assert {:ok, _} =
               check(%{
                 ".bazelrc" => "common --check_direct_dependencies=error\nbuild:release -c opt # --remote_cache\n",
                 ".bazelversion" => "9.1.1\n",
                 "any2bazel.json" => ~s({"bazel_args": ["-c", "opt", "--copt=-O3"]}),
                 "BUILD.bazel" => ~s{cc_test(name = "t", local_defines = ["X"])\n}
               })
    end

    test "no file carries the agent's ChatGPT token or any other JWT" do
      token = "sk-chatgpt-token-0123456789abcdef"
      assert {:error, :credential, _} = check(%{"BUILD.bazel" => "# " <> token}, [], [token])

      assert {:error, :credential, _} =
               check(%{"BUILD.bazel" => "# eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxMjM0In0.c2lnbmF0dXJlMTI"})
    end
  end

  defp check(changed, deleted \\ [], secrets \\ []),
    do: Deliverable.check(%{"changed" => changed, "deleted" => deleted}, secrets)

  describe "the agent runs on the user's ChatGPT plan, so start" do
    test "is refused until the user connected ChatGPT", %{account: account} do
      user = AccountsFixtures.user_fixture()

      assert {:error, changeset} = BazelMigrations.start(account, user, @attrs)
      assert "connect ChatGPT first" in errors_on(changeset).repository
      refute_enqueued(worker: RunMigration)
    end

    test "is refused for a user the feature flag doesn't name", %{account: account, user: user} do
      stub(FunWithFlags, :enabled?, fn :bazel_migrations, [for: _] -> false end)

      assert {:error, changeset} = BazelMigrations.start(account, user, @attrs)
      assert "Zero to Bazel isn't available to you yet" in errors_on(changeset).repository
      refute_enqueued(worker: RunMigration)
    end

    test "is refused while Tuist has no client ID, even with a stored connection", %{account: account, user: user} do
      stub(Tuist.Environment, :chatgpt_client_id, fn -> nil end)

      assert {:error, _} = BazelMigrations.start(account, user, @attrs)
      refute_enqueued(worker: RunMigration)
    end
  end

  defp sha256(data), do: Base.encode16(:crypto.hash(:sha256, data), case: :lower)

  defp connect(user) do
    Tuist.Repo.insert!(%ChatGPTConnection{
      user_id: user.id,
      client_id: "oaiapp_test",
      subject: "sub",
      access_token: "token",
      expires_at: DateTime.add(DateTime.utc_now(:second), 3600)
    })
  end
end
