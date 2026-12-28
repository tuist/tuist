defmodule Tuist.Sandboxes.ClaudeCodeSnapshotsTest do
  use TuistTestSupport.Cases.DataCase, async: true
  use Mimic

  import Ecto.Query
  import TuistTestSupport.Fixtures.AccountsFixtures
  import TuistTestSupport.Fixtures.ProjectsFixtures
  import TuistTestSupport.Fixtures.SandboxesFixtures

  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authentication
  alias Tuist.GitHub
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Runners.GitLab.Client
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AgentEnvironment
  alias Tuist.Sandboxes.Capacity
  alias Tuist.Sandboxes.ClaudeCodeSnapshots
  alias Tuist.Sandboxes.CommandCredentials
  alias Tuist.Sandboxes.Commands
  alias Tuist.Sandboxes.DiskSnapshot
  alias Tuist.Sandboxes.DiskSnapshots
  alias Tuist.Sandboxes.Nodes
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.RepositorySetups
  alias Tuist.Sandboxes.RepositorySnapshotBuild
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.SandboxCommand
  alias Tuist.Sandboxes.Workers.BuildRepositorySnapshotWorker
  alias Tuist.VCS

  @setup_script "mise install && mix compile\n"

  setup do
    account = account_fixture()

    agent_environment =
      agent_environment_fixture(
        account: account,
        kind: :claude_code,
        anthropic_environment_id: "ccpool_01linux",
        setup_script: @setup_script
      )

    test_pid = self()
    stub(Tuist.Environment, :runners_cluster_network_platforms, fn -> [] end)
    stub(Capacity, :place, fn _sandbox -> {:ok, "node-a"} end)
    stub(Capacity, :admit_turn, fn _sandbox, fun -> fun.() end)

    stub(Nodes, :connected_nodes, fn ->
      [%{name: "node-a", disk: %{}, templates: [%{name: "default", ready: true, tag: "sha-new", rootfs_bytes: 1}]}]
    end)

    installation = %{installation_id: "123", account_id: account.id}
    stub(VCS, :get_github_app_installation_for_account, fn _account_id -> {:ok, installation} end)

    stub(GitHub.Client, :get_repository, fn ^installation, _repository -> {:ok, %{"default_branch" => "main"}} end)
    stub(GitHub.Client, :get_branch, fn ^installation, _repository, "main" -> {:ok, %{"commit" => %{"sha" => "c1"}}} end)

    # No repository commits a `[sandbox.macos]` setup unless a test says so.
    stub(GitHub.App, :get_installation_token, fn ^installation -> {:ok, %{token: "ghs_read"}} end)
    stub(GitHub.Client, :get_repository_content, fn _repository, _opts -> {:error, :not_found} end)

    stub(GitHub.App, :create_scoped_installation_token, fn ^installation, ["app"], %{contents: "read"} ->
      {:ok, %{token: "ghs_secret_token", expires_at: DateTime.utc_now()}}
    end)

    {:ok, build} =
      DiskSnapshots.start_build(agent_environment, "acme/app", ClaudeCodeSnapshots.setup_sha256(@setup_script))

    %{account: account, agent_environment: agent_environment, build: build, test_pid: test_pid}
  end

  # Answers the node's commands, reporting each to the test.
  defp stub_node(test_pid, exec_stdout \\ "") do
    stub(Nodes, :call, fn
      "node-a", "exec", %{env: %{"TUIST_STDOUT_OFFSET" => offset} = env}, opts ->
        command = Repo.get!(SandboxCommand, env["TUIST_COMMAND_ID"])
        offset = String.to_integer(offset)
        size = byte_size(exec_stdout)
        count = min(String.to_integer(env["TUIST_CHUNK"]), max(size - offset, 0))
        output = binary_part(exec_stdout, min(offset, size), count)
        opts[:on_stream].({:stdout, "#{command.status} #{command.exit_code || "-"} #{size} 0 -\n" <> output})
        {:ok, %{"exit_code" => 0}}

      "node-a", "exec", args, opts ->
        send(test_pid, {:exec, args})
        if exec_stdout != "", do: opts[:on_stream].({:stdout, exec_stdout})
        {:ok, %{"exit_code" => 0}}

      "node-a", command, args, _opts ->
        send(test_pid, {String.to_atom(command), args})

        {:ok,
         case command do
           "create" -> %{"template_tag" => "sha-new"}
           "pause" -> %{"disks_synced" => true}
           _other -> %{}
         end}
    end)
  end

  defp node_calls do
    receive do
      call -> [call | node_calls()]
    after
      0 -> []
    end
  end

  defp finish_command(build, exit_code) do
    Repo.update_all(from(c in SandboxCommand, where: c.id == ^build.id),
      set: [status: :exited, exit_code: exit_code, finished_at: DateTime.utc_now(:second)]
    )
  end

  defp advance(build), do: perform_job(BuildRepositorySnapshotWorker, %{disk_snapshot_id: build.id})

  test "a build runs the script in a builder sandbox, saves its paused disks and deletes the builder", %{
    agent_environment: agent_environment,
    build: build,
    test_pid: test_pid
  } do
    stub_node(test_pid)

    assert {:snooze, 30} = advance(build)
    assert [{:create, create}, {:exec, start}] = node_calls()
    assert create.sandbox_id == build.id

    # One detached command clones as the runner's user and runs the script.
    # Only the clone reads the token: it is neither in the recorded command
    # nor in the environment, which the script could read with sudo.
    command = start.env["TUIST_COMMAND"]
    assert command =~ "git clone --quiet"
    assert command =~ "'/workspace/claude-code/acme/app' 'https://github.com/acme/app'"
    assert command =~ "'mise install && mix compile\n'"
    token = Base.encode64("x-access-token:ghs_secret_token")
    assert start.env["TUIST_COMMAND_SECRETS"] =~ "GIT_CONFIG_VALUE_0=AUTHORIZATION: basic #{token}\n"
    refute Enum.any?(Map.delete(start.env, "TUIST_COMMAND_SECRETS"), fn {_name, value} -> value =~ token end)
    assert start.env["TUIST_URL"] == Tuist.Environment.app_url()
    refute Map.has_key?(start.env, "TUIST_OIDC_TOKEN")
    assert %SandboxCommand{command: ^command, status: :running} = Repo.get!(SandboxCommand, build.id)

    # The command still runs.
    assert {:snooze, 30} = advance(build)
    assert node_calls() == []

    finish_command(build, 0)
    assert :ok = advance(build)
    assert [{:pause, _pause}, {:status, _status}, {:save_disks, save}, {:delete, delete}] = node_calls()
    assert save.sandbox_id == build.id
    refute Map.has_key?(save, :shutdown)
    assert delete.sandbox_id == build.id

    assert %DiskSnapshot{state: :ready, repository: "acme/app", template_tag: "sha-new", node_name: "node-a"} =
             snapshot = Repo.get!(DiskSnapshot, save.snapshot_id)

    assert snapshot.agent_environment_id == agent_environment.id
    assert snapshot.setup_sha256 == build.setup_sha256
    refute Repo.get(DiskSnapshot, build.id)
    refute Repo.get(Sandbox, build.id)

    assert {:ok, %{state: "ready", snapshot_id: snapshot_id, template_tag: "sha-new", logs_available: true}} =
             RepositorySnapshotBuild.get(%{id: agent_environment.account_id}, build.id)

    assert snapshot_id == snapshot.id

    # Sessions boot from it now.
    assert ClaudeCodeSnapshots.find(agent_environment, %{owner: "acme", name: "app"}).id == snapshot.id
  end

  test "a macOS build runs the script as the guest's user and saves the builder's disks on its host", %{
    account: account,
    test_pid: test_pid
  } do
    agent_environment =
      agent_environment_fixture(
        account: account,
        kind: :claude_code,
        anthropic_environment_id: "ccpool_01macos",
        platform: :darwin,
        template: "default",
        vcpus: 8,
        memory_mb: 8192,
        setup_script: @setup_script
      )

    {:ok, build} =
      DiskSnapshots.start_build(agent_environment, "acme/app", ClaudeCodeSnapshots.setup_sha256(@setup_script))

    stub_node(test_pid)

    assert {:snooze, 30} = advance(build)
    assert [{:create, create}, {:hold_residency, _hold}, {:exec, start}] = node_calls()
    assert create.sandbox_id == build.id
    assert %Sandbox{platform: :darwin} = Repo.get!(Sandbox, build.id)

    # macOS runs guest commands as `runner` already: no runuser, which the
    # guest lacks.
    command = start.env["TUIST_COMMAND"]
    assert command =~ "git clone --quiet"
    refute command =~ "runuser"
    assert command =~ "'/Users/runner/work/claude-code/acme/app' 'https://github.com/acme/app'"

    finish_command(build, 0)
    assert :ok = advance(build)
    calls = node_calls()
    assert {:pause, pause} = List.keyfind(calls, :pause, 0)
    assert {:save_disks, save} = List.keyfind(calls, :save_disks, 0)
    assert List.keymember?(calls, :delete, 0)
    assert pause.sync_disks
    assert save.sandbox_id == build.id
    # A Mac builder is shut down cleanly instead of checkpointed.
    assert save.shutdown

    assert %DiskSnapshot{state: :ready, platform: :darwin, repository: "acme/app"} =
             snapshot = Repo.get!(DiskSnapshot, save.snapshot_id)

    assert ClaudeCodeSnapshots.find(agent_environment, %{owner: "acme", name: "app"}).id == snapshot.id
  end

  test "a Mac a Linux session creates for a connected repository has its snapshot built where sync puts the worktree",
       %{account: account, agent_environment: agent_environment, test_pid: test_pid} do
    {:ok, agent_environment} =
      Sandboxes.update_agent_environment(agent_environment, %{macos_setup_script: "mise install && tuist generate\n"})

    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])

    stub(Nodes, :connected_nodes, fn ->
      [%{name: "node-a", disk: %{}, templates: [%{name: "macos", ready: true, tag: "sha-new", rootfs_bytes: 1}]}]
    end)

    stub_node(test_pid)

    # The environment's own Linux snapshot of the repository, which a Mac's
    # must leave alone.
    {:ok, linux_snapshot} =
      %DiskSnapshot{state: :ready}
      |> DiskSnapshot.create_changeset(%{
        account_id: account.id,
        agent_environment_id: agent_environment.id,
        repository: "acme/app",
        setup_sha256: ClaudeCodeSnapshots.setup_sha256(@setup_script),
        node_name: "node-a",
        template: "default",
        workspace_gb: agent_environment.workspace_gb,
        last_used_at: DateTime.utc_now(:second)
      })
      |> Repo.insert()

    # Named in another case, the repository takes its connected name.
    assert {:ok, %{snapshot: nil, repository: "acme/app", template: "macos"} = source} =
             ClaudeCodeSnapshots.mac_source(account, "ACME/app", %{platform: "darwin"})

    assert :ok = ClaudeCodeSnapshots.request_mac_build(source)

    assert %DiskSnapshot{state: :building, platform: :darwin, template: "macos"} =
             build =
             Repo.one!(from(d in DiskSnapshot, where: d.state == :building and d.platform == :darwin))

    assert {:snooze, 30} = advance(build)
    assert [{:create, create}, {:hold_residency, _hold}, {:exec, start}] = node_calls()
    assert create.template == "macos"
    assert %Sandbox{platform: :darwin, vcpus: 8} = Repo.get!(Sandbox, build.id)

    # Cloned to `$HOME/work/<name>`, sync's default path, with the macOS
    # script, and recorded as sync records what it sent.
    command = start.env["TUIST_COMMAND"]
    assert command =~ "'/Users/runner/work/app' 'https://github.com/acme/app'"
    assert command =~ "'mise install && tuist generate\n'"
    assert command =~ ~S|state="$HOME/.tuist-sync/|
    assert command =~ "git rev-parse HEAD > \"$state/commit\""

    # Its script signs in with the CI preset on the account's cache while the
    # build runs, so its compilation cache publishes, and the build removes
    # the session before saving.
    stub(Tuist.FeatureFlags, :sandboxes_enabled?, fn _account -> true end)
    assert {:ok, %{sandbox_command: claims}} = CommandCredentials.claims(start.env["TUIST_OIDC_TOKEN"])
    assert {:ok, %{id: account_id}, grant} = CommandCredentials.account_grant(claims)
    assert account_id == account.id
    assert grant == %{"all_projects" => true, "scopes" => ["ci"], "snapshot_build_command_id" => build.id}
    # It drains the compilation cache's publications before stopping every
    # Tuist launch agent, and fails when a record remains.
    assert command =~ ~r/tuist-cas-proxy.* --drain .*exit 1\n  fi\ndone\nagents=\$\(launchctl list/s
    assert command =~ ~S|for config in "${TUIST_XDG_CONFIG_HOME:-}" "${XDG_CONFIG_HOME:-}" "$HOME/.config"; do|
    assert command =~ ~S|find "$HOME" /private/tmp -type f -path |
    # It keeps DerivedData, compilation cache included, and flushes it to
    # disk once the cache's writers, and whatever `lsof` still finds in it,
    # have exited.
    assert command =~
             ~r/pgrep -x XCBBuildService.*lsof -n -w -t \+D "\$store".*find "\$derived_data" -type f -exec perl .*fcntl\(\$f, 51, 0\)/s

    refute command =~ "rm -rf \"$derived_data\""
    assert command =~ "unset GIT_TERMINAL_PROMPT\n"
    # It deletes the simulators the script created and keeps the image's,
    # which a session's Mac boots.
    assert command =~ ~r/image_devices=\$\(devices\)\n.* sh "\$script".*grep -qxF "\$device" \|\| xcrun simctl delete/s
    refute command =~ "simctl delete all"

    finish_command(build, 0)
    assert :ok = advance(build)
    assert {:error, :sandbox_command_not_running} = CommandCredentials.account_grant(claims)

    # It records the default branch's head it cloned.
    assert %DiskSnapshot{state: :ready, platform: :darwin, template: "macos", template_tag: "sha-new", commit_sha: "c1"} =
             snapshot =
             Repo.one!(from(d in DiskSnapshot, where: d.state == :ready and d.platform == :darwin))

    assert Repo.get(DiskSnapshot, linux_snapshot.id)

    # The next Mac of that Xcode boots from it; another Xcode's has none yet.
    assert {:ok, %{snapshot: %DiskSnapshot{id: id}}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin"})

    assert id == snapshot.id

    assert {:ok, %{snapshot: nil, template: "macos-xcode-1-2"}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin", template: "macos-xcode-1-2"})

    # A Mac that boots from it builds nothing new while it is recent, and has
    # it built again once it is older than six hours.
    building = fn ->
      Repo.aggregate(from(d in DiskSnapshot, where: d.state == :building and d.platform == :darwin), :count)
    end

    assert {:ok, source} = ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin"})
    assert :ok = ClaudeCodeSnapshots.request_mac_build(source)
    assert building.() == 0

    snapshot
    |> Ecto.Changeset.change(inserted_at: DateTime.add(DateTime.utc_now(:second), -7, :hour))
    |> Repo.update!()

    assert {:ok, %{snapshot: %DiskSnapshot{}} = source} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin"})

    assert :ok = ClaudeCodeSnapshots.request_mac_build(source)
    assert building.() == 1
  end

  defp commit_tuist_toml(repository, content) do
    stub(GitHub.Client, :get_repository_content, fn
      %{repository_full_handle: ^repository, token: "ghs_read"}, opts ->
        assert opts[:path] == "tuist.toml"
        {:ok, %{path: "tuist.toml", content: content}}

      _other, _opts ->
        {:error, :not_found}
    end)
  end

  test "a repository's committed prebuild prepares its Macs, and an explicit build retries after a failure", %{
    account: account,
    agent_environment: agent_environment,
    test_pid: test_pid
  } do
    {:ok, _environment} =
      Sandboxes.update_agent_environment(agent_environment, %{macos_setup_script: "environment script\n"})

    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])
    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/plain"])

    commit_tuist_toml("acme/app", """
    project = "acme/app"

    [sandbox.macos]
    prebuild = "./scripts/sandbox-prebuild"
    boot = "scripts/sandbox-boot"
    """)

    stub(Nodes, :connected_nodes, fn ->
      [%{name: "node-a", disk: %{}, templates: [%{name: "macos", ready: true, tag: "sha-new", rootfs_bytes: 1}]}]
    end)

    stub_node(test_pid)

    # The committed setup replaces the Linux environment's macOS script for
    # its repository, in a row no agent environment list shows.
    assert {:ok, %{agent_environment: setup, snapshot: nil} = source} =
             ClaudeCodeSnapshots.mac_source(account, "ACME/app", %{platform: "darwin"})

    assert %{kind: :repository_setup, repository: "acme/app"} = setup
    assert source.config == %{prebuild: "scripts/sandbox-prebuild", boot: "scripts/sandbox-boot", xcode: nil, os: nil}
    refute Enum.any?(Sandboxes.list_agent_environments(account), &(&1.id == setup.id))

    assert {:ok, [%{repository: "acme/app", prebuild: "scripts/sandbox-prebuild", commit_sha: nil}]} =
             Query.run(:list_repository_setups, account, %{})

    # A repository without one keeps the environment's script.
    assert {:ok, %{agent_environment: %{id: environment_id}, config: nil}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/plain", %{platform: "darwin"})

    assert environment_id == agent_environment.id

    # The build runs the committed script from the clone, marked as a snapshot build.
    assert :ok = ClaudeCodeSnapshots.request_mac_build(source)
    build = Repo.one!(from(d in DiskSnapshot, where: d.agent_environment_id == ^setup.id))
    assert %DiskSnapshot{state: :building, platform: :darwin, template: "macos", repository: "acme/app"} = build

    assert {:snooze, 30} = advance(build)
    assert [{:create, _create}, {:hold_residency, _hold}, {:exec, start}] = node_calls()
    command = start.env["TUIST_COMMAND"]
    assert command =~ "'/Users/runner/work/app' 'https://github.com/acme/app'"
    assert command =~ "'export TUIST_SANDBOX_SNAPSHOT=1\nexec ./scripts/sandbox-prebuild\n'"
    assert command =~ ~S|state="$HOME/.tuist-sync/|

    assert %RepositorySnapshotBuild{platform: "darwin", template: "macos", vcpus: 8} =
             Repo.get!(RepositorySnapshotBuild, build.id)

    # An explicit build of the same snapshot conflicts while one runs...
    assert {:error, :prebuild_in_progress} =
             Query.run(:create_prebuild, account, %{"repository" => "acme/app", "platform" => "darwin"})

    # ...and starts again at once after a failure, which otherwise holds the key for an hour.
    :ok = DiskSnapshots.fail_build(build, "exit 1")

    assert {:ok, %{state: "building", repository: "acme/app", platform: "darwin"} = retried} =
             Query.run(:create_prebuild, account, %{"repository" => "acme/app"})

    refute retried.id == build.id
    refute Map.has_key?(retried, :stdout)

    assert {:error, :no_repository_setup} =
             Query.run(:create_prebuild, account, %{"repository" => "acme/other", "platform" => "darwin"})
  end

  test "a repository whose tuist.toml drops its prebuild loses its setup and snapshots", %{account: account} do
    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])

    {:ok, setup} =
      %AgentEnvironment{account_id: account.id}
      |> AgentEnvironment.repository_setup_changeset(%{
        account_id: account.id,
        repository: "acme/app",
        macos_setup_script: RepositorySetups.prebuild_command("scripts/old")
      })
      |> Repo.insert()

    {:ok, _build} = DiskSnapshots.start_build(%{setup | account: account}, "acme/app", "hash", platform: :darwin)

    commit_tuist_toml("acme/app", "[sandbox.macos]\nboot = \"scripts/boot\"\n")

    # Only `boot` is left: no environment builds a snapshot, and the Mac still runs it.
    assert {:ok, %{agent_environment: nil, snapshot: nil, config: %{prebuild: nil, boot: "scripts/boot"}}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin"})

    refute Repo.get(AgentEnvironment, setup.id)
    refute Repo.exists?(from(d in DiskSnapshot, where: d.agent_environment_id == ^setup.id))
  end

  test "malformed sandbox tables and paths leaving the repository are refused" do
    assert {:ok, nil} = RepositorySetups.parse("[project]\nname = \"app\"\n")

    assert {:ok, %{prebuild: "bin/prebuild", boot: nil}} =
             RepositorySetups.parse("[sandbox.macos]\nprebuild = \"bin/prebuild\"\n")

    # `[sandbox.linux]` is read on its own and never shows up as macOS setup.
    linux_only = ~s([sandbox.linux]\nprebuild = "bin/linux-prebuild"\nboot = "bin/linux-boot"\n)
    assert {:ok, nil} = RepositorySetups.parse(linux_only)

    assert {:ok, %{prebuild: "bin/linux-prebuild", boot: "bin/linux-boot"}} =
             RepositorySetups.parse(linux_only, :linux)

    assert {:ok, nil} = RepositorySetups.parse("[sandbox.macos]\nprebuild = \"bin/prebuild\"\n", :linux)

    # The macOS table can pin its Macs' Xcode and macOS, with or without scripts.
    assert {:ok, %{prebuild: "bin/prebuild", boot: nil, xcode: "26.1.1", os: "macos-27"}} =
             RepositorySetups.parse(~s([sandbox.macos]\nprebuild = "bin/prebuild"\nxcode = "26.1.1"\nos = "macos-27"\n))

    assert {:ok, %{prebuild: nil, boot: nil, xcode: "27.3-beta", os: nil}} =
             RepositorySetups.parse(~s([sandbox.macos]\nxcode = "27.3-beta"\n))

    # A Linux table has no toolchain to pin.
    assert {:ok, linux} = RepositorySetups.parse(~s([sandbox.linux]\nprebuild = "bin/p"\nxcode = "27.2"\n), :linux)
    assert linux == %{prebuild: "bin/p", boot: nil}

    for content <- [
          ~s([sandbox.macos]\nxcode = 27.2\n),
          ~s([sandbox.macos]\nxcode = "latest"\n),
          ~s([sandbox.macos]\nxcode = "27.2; rm -rf /"\n),
          ~s([sandbox.macos]\nprebuild = "bin/prebuild"\nos = "27"\n),
          ~s([sandbox.macos]\nos = "macos-27.2"\n),
          ~s([sandbox.linux]\nprebuild = "../escape"\n[sandbox.macos]\nprebuild = "bin/prebuild"\n),
          "sandbox = \"linux\"\n",
          "[sandbox.macos]\nprebuild = \"../escape\"\n",
          "[sandbox.macos]\nprebuild = \"/usr/bin/true\"\n",
          "[sandbox.macos]\nboot = 1\n",
          "[sandbox.macos\n"
        ] do
      assert {:error, :invalid_repository_config} = RepositorySetups.parse(content)
    end
  end

  test "remote builds read [remote.macos] on top of the macOS setup" do
    content = ~s"""
    [sandbox.macos]
    boot = "bin/boot"
    xcode = "27.1"

    [[remote.macos.caches]]
    key = "spm"
    paths = ["Tuist/.build", "~/Library/Caches/org.swift.swiftpm"]
    size = "30gb"
    """

    # `prepare` falls back to `boot`.
    assert {:ok, %{prepare: "bin/boot", xcode: "27.1", caches: [%{key: "spm", size: "30gb", paths: [_, _]}]}} =
             RepositorySetups.parse(content, :remote)

    assert {:ok, %{prepare: "bin/prepare", boot: nil, caches: []}} =
             RepositorySetups.parse(~s([remote.macos]\nprepare = "bin/prepare"\n), :remote)

    # A remote table never changes what sandboxes read.
    assert {:ok, %{boot: "bin/boot"} = macos} = RepositorySetups.parse(content)
    refute Map.has_key?(macos, :caches)

    for cache <- [
          ~s(key = "tuist-xcode"\npaths = ["x"]),
          ~s(key = "spm"\npaths = ["../escape"]),
          ~s(key = "spm"\npaths = ["/etc"]),
          ~s(key = "spm"\npaths = []),
          ~s(key = "spm"\npaths = ["x"]\nsize = "lots"),
          ~s(key = "bad key"\npaths = ["x"])
        ] do
      assert {:error, :invalid_repository_config} =
               RepositorySetups.parse("[[remote.macos.caches]]\n" <> cache <> "\n", :remote)
    end
  end

  test "Gradle remote builds read [remote.linux] on top of the Linux setup, never the macOS one" do
    content = ~s"""
    [sandbox.linux]
    boot = "bin/linux-boot"

    [remote.macos]
    prepare = "bin/macos-prepare"

    [remote.linux]
    profile = "linux-large"
    java = "21"

    [[remote.linux.caches]]
    key = "npm"
    paths = ["~/.npm"]
    """

    assert {:ok, %{prepare: "bin/linux-boot", profile: "linux-large", java: "21", caches: [%{key: "npm"}]}} =
             RepositorySetups.parse(content, :remote_linux)

    assert {:ok, %{prepare: nil, profile: nil, java: nil, caches: []}} =
             RepositorySetups.parse(~s([remote.macos]\nprepare = "bin/macos-prepare"\n), :remote_linux)

    for table <- [~s(java = "21.0.1"), ~s(java = 21), ~s(profile = "Linux Large"), ~s(prepare = "../escape")] do
      assert {:error, :invalid_repository_config} =
               RepositorySetups.parse("[remote.linux]\n" <> table <> "\n", :remote_linux)
    end
  end

  test "a Mac created without its repository's snapshot runs the prebuild itself, and its commands wait for it", %{
    account: account,
    test_pid: test_pid
  } do
    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])
    commit_tuist_toml("acme/app", ~s([sandbox.macos]\nprebuild = "bin/prebuild"\nboot = "bin/boot"\n))

    stub(Nodes, :connected_nodes, fn ->
      [%{name: "node-a", disk: %{}, templates: [%{name: "macos", ready: true, tag: "sha-new", rootfs_bytes: 1}]}]
    end)

    stub_node(test_pid)

    assert {:ok, %{id: id}} =
             Query.run(
               :create,
               account,
               %{"platform" => "darwin", "repository" => "acme/app"},
               {:mcp_user, Repo.get!(User, account.user_id)}
             )

    setup_command = Repo.get!(SandboxCommand, id)
    assert setup_command.command =~ "'https://github.com/acme/app' 'bin/prebuild' 'bin/boot'"
    assert setup_command.command =~ ~S|state="$HOME/.tuist-sync/|
    # It runs the repository's boot itself, so the first command doesn't wait for it.
    assert setup_command.command =~ "\n__tuist_sandbox_boot\n' 'setup'"

    starts =
      for {:exec, %{env: %{"TUIST_COMMAND_ID" => command_id} = env}} <- node_calls(),
          do: {command_id, env}

    {_id, setup_env} = Enum.find(starts, fn {command_id, _env} -> command_id == id end)
    # The clone's token reaches only the setup command, which waits for nothing.
    assert setup_env["GIT_CONFIG_VALUE_0"] =~ "AUTHORIZATION: basic"
    # The prebuild signs in with the cache access of the user behind the MCP credential.
    assert {:ok, %{sandbox_command: %{"grant" => %{"all_projects" => true, "scopes" => ["ci"]}}}} =
             CommandCredentials.claims(setup_env["TUIST_OIDC_TOKEN"])

    assert setup_env["TUIST_GENERATE_CACHE_PROFILE"] == "none"
    refute setup_env["TUIST_COMMAND"] =~ "__tuist_sandbox_setup"

    # The simulator boots alongside the setup; the caller's commands wait for it.
    {_id, device_env} = Enum.find(starts, fn {command_id, _env} -> command_id != id end)
    refute device_env["TUIST_COMMAND"] =~ "__tuist_sandbox_setup"

    sandbox = Sandboxes.get_sandbox_by_id(id)
    assert {:ok, _command} = Commands.start(sandbox, %{command: "tuist build"})
    assert [script] = for({:exec, %{env: %{"TUIST_COMMAND" => script}}} <- node_calls(), do: script)
    assert script =~ ~s|d="$HOME/.cache/tuist/commands/#{id}"|
    assert String.ends_with?(script, "tuist build")

    # A ready snapshot only its full host holds, not archived yet, boots the
    # template elsewhere: that Mac clones and runs the prebuild too.
    from(d in DiskSnapshot, where: d.state == :building and d.platform == :darwin)
    |> Repo.one!()
    |> Ecto.Changeset.change(state: :ready, node_name: "node-b", template_tag: "sha-new", commit_sha: "c1")
    |> Repo.update!()

    stub(Capacity, :place, fn _sandbox, _filter, _opts -> {:error, :no_capacity} end)

    assert {:ok, %{id: fallback_id}} =
             Query.run(
               :create,
               account,
               %{"platform" => "darwin", "repository" => "acme/app"},
               {:mcp_user, user_fixture()}
             )

    assert Repo.get!(SandboxCommand, fallback_id).command =~ "'https://github.com/acme/app' 'bin/prebuild' 'bin/boot'"
  end

  test "a Linux sandbox for a repository boots from its [sandbox.linux] prebuild once one is ready", %{
    account: account,
    build: agent_build,
    test_pid: test_pid
  } do
    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])
    commit_tuist_toml("acme/app", ~s([sandbox.linux]\nprebuild = "bin/prebuild"\n))
    stub_node(test_pid)

    # Without a ready prebuild it boots bare, claims no checkout, and asks
    # for the prebuild the next one boots from.
    assert {:ok, %{id: bare_id}} =
             Query.run(:create, account, %{"repository" => "acme/app"}, {:mcp_user, user_fixture()})

    assert %Sandbox{platform: :linux, repository: nil} = Repo.get!(Sandbox, bare_id)

    build =
      Repo.one!(from(d in DiskSnapshot, where: d.state == :building and d.platform == :linux and d.id != ^agent_build.id))

    # The prebuild signs in with the CI preset on the account's cache, and,
    # since any member's sandbox boots from its disks, the build removes the
    # session the CLI stored before saving them.
    node_calls()
    assert {:snooze, 30} = advance(build)
    assert {:exec, start} = List.keyfind(node_calls(), :exec, 0)
    command = start.env["TUIST_COMMAND"]
    assert command =~ "'/workspace/amp/repo' 'https://github.com/acme/app'"
    stub(Tuist.FeatureFlags, :sandboxes_enabled?, fn _account -> true end)
    assert {:ok, %{sandbox_command: claims}} = CommandCredentials.claims(start.env["TUIST_OIDC_TOKEN"])

    assert {:ok, _account, %{"all_projects" => true, "scopes" => ["ci"]} = grant} =
             CommandCredentials.account_grant(claims)

    assert command =~
             ~r/sh "\$script" \|\| status=\$\?\n.*kill -\$signal -1.*\nfind \/ \/workspace .* -delete\n/s

    # A copy the removal missed is refused once the build's command ended.
    {:ok, session, _claims} = Tuist.Guardian.encode_and_sign(account, Map.put(grant, "type", "account"))
    assert %AuthenticatedAccount{} = Authentication.authenticated_subject(session)
    finish_command(build, 0)
    refute Authentication.authenticated_subject(session)

    snapshot =
      build
      |> Ecto.Changeset.change(state: :ready, node_name: "node-a", template_tag: "sha-new", commit_sha: "c1")
      |> Repo.update!()

    node_calls()

    assert {:ok, %{id: id}} =
             Query.run(:create, account, %{"repository" => "acme/app"}, {:mcp_user, user_fixture()})

    assert %Sandbox{platform: :linux, repository: "acme/app"} = Repo.get!(Sandbox, id)
    assert {:create, create} = List.keyfind(node_calls(), :create, 0)
    assert create.sandbox_id == id
    assert inspect(create) =~ snapshot.id
    # The Mac's clone-and-prebuild command has no place on Linux.
    refute Repo.get(SandboxCommand, id)
  end

  test "a GitLab project's prebuild is read and cloned with the account's GitLab connection, never in members' Macs", %{
    account: account,
    test_pid: test_pid
  } do
    url = "https://gitlab.example.com"

    Repo.insert!(%Tuist.Runners.GitLab.Connection{
      account_id: account.id,
      url: url,
      runner_token: "glrt-runner",
      api_token: "glpat-secret"
    })

    project = %{"id" => 42, "path_with_namespace" => "iOS/App", "default_branch" => "main"}
    toml = Base.encode64(~s([sandbox.macos]\nprebuild = "bin/prebuild"\nboot = "bin/boot"\n))

    stub(Client, :get_project, fn
      ^url, "glpat-secret", "ios/app" -> {:ok, project}
      _url, _token, _path -> {:error, :not_found}
    end)

    stub(Client, :get_file, fn
      ^url, "glpat-secret", 42, "tuist.toml", "main" -> {:ok, %{"content" => toml, "encoding" => "base64"}}
      _url, _token, _project, _path, _ref -> {:error, :not_found}
    end)

    stub(Client, :get_branch, fn ^url, "glpat-secret", 42, "main" ->
      {:ok, %{"commit" => %{"id" => "g1"}}}
    end)

    stub(Nodes, :connected_nodes, fn ->
      [%{name: "node-a", disk: %{}, templates: [%{name: "macos", ready: true, tag: "sha-new", rootfs_bytes: 1}]}]
    end)

    stub_node(test_pid)

    # A CI job names the project by its clone URL; it is kept under GitLab's own path.
    assert {:ok, %{state: "building", repository: "gitlab.example.com/iOS/App", platform: "darwin"} = prebuild} =
             Query.run(:create_prebuild, account, %{"repository" => "https://gitlab.example.com/ios/app.git"})

    build = Repo.get!(DiskSnapshot, prebuild.id)
    assert {:snooze, 30} = advance(build)
    assert [{:create, _create}, {:hold_residency, _hold}, {:exec, start}] = node_calls()

    command = start.env["TUIST_COMMAND"]
    assert command =~ "'/Users/runner/work/App' 'https://gitlab.example.com/iOS/App.git'"
    header = "AUTHORIZATION: basic " <> Base.encode64("oauth2:glpat-secret")

    assert start.env["TUIST_COMMAND_SECRETS"] ==
             "GIT_CONFIG_COUNT=1\nGIT_CONFIG_KEY_0=http.https://gitlab.example.com/.extraheader\nGIT_CONFIG_VALUE_0=#{header}\n"

    refute Map.has_key?(start.env, "GIT_CONFIG_VALUE_0")
    refute command =~ "glpat-secret"
    assert %DiskSnapshot{commit_sha: "g1"} = Repo.get!(DiskSnapshot, build.id)

    # A member's Mac without a ready prebuild runs `boot` but neither clones
    # nor gets the token.
    assert {:ok, %{id: id}} =
             Query.run(
               :create,
               account,
               %{"platform" => "darwin", "repository" => "gitlab.example.com/ios/app"},
               {:mcp_user, user_fixture()}
             )

    assert %Sandbox{repository: "gitlab.example.com/iOS/App"} = Sandboxes.get_sandbox_by_id(id)
    assert Repo.get!(SandboxCommand, id).command =~ "'' '' 'bin/boot'"
    refute Repo.get!(SandboxCommand, id).command =~ "git clone"

    setup_env =
      Enum.find_value(node_calls(), fn
        {:exec, %{env: %{"TUIST_COMMAND_ID" => ^id} = env}} -> env
        _call -> nil
      end)

    refute Map.has_key?(setup_env, "GIT_CONFIG_VALUE_0")

    # Another account, without a GitLab connection, cannot name the project.
    assert {:error, :no_repository_setup} =
             Query.run(:create_prebuild, account_fixture(), %{"repository" => "gitlab.example.com/ios/app"})
  end

  test "only a Mac for a repository connected to the account's projects has a snapshot source", %{
    account: account,
    agent_environment: agent_environment
  } do
    other_account = account_fixture()
    project_fixture(account: other_account, vcs_connection: [repository_full_handle: "acme/secret"])
    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])

    # The environment has no macOS setup script yet.
    assert {:ok, nil} = ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin"})

    {:ok, _agent_environment} =
      Sandboxes.update_agent_environment(agent_environment, %{macos_setup_script: "mise install\n"})

    assert {:ok, %{repository: "acme/app"}} = ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin"})
    assert {:ok, nil} = ClaudeCodeSnapshots.mac_source(account, "acme/secret", %{platform: "darwin"})
    assert {:ok, nil} = ClaudeCodeSnapshots.mac_source(account, "acme/app", %{})
    assert {:ok, nil} = ClaudeCodeSnapshots.mac_source(account, nil, %{platform: "darwin"})
    assert {:error, :invalid_parameters} = ClaudeCodeSnapshots.mac_source(account, "acme", %{platform: "darwin"})
  end

  test "a Mac whose Xcode a bundle holds builds and finds its snapshot on the bundle's template", %{
    account: account,
    agent_environment: agent_environment
  } do
    {:ok, _environment} =
      Sandboxes.update_agent_environment(agent_environment, %{macos_setup_script: "mise install && tuist generate\n"})

    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])
    stub(Tuist.Environment, :macos_sandbox_xcode_versions, fn -> ["26.6", "27.2"] end)
    stub(Tuist.Environment, :macos_sandbox_bundles, fn -> [%{name: "bundle-27", xcode_versions: ["27.2"]}] end)

    stub(Nodes, :connected_nodes, fn ->
      [
        %{
          name: "node-a",
          platform: "darwin",
          disk: %{},
          templates: [%{name: "macos-bundle-27-xcode-27-2", ready: true, tag: "sha-b27", rootfs_bytes: 1}]
        }
      ]
    end)

    # The create moves to the bundle, so the build is of the bundle's template,
    # the one its builder boots and its snapshot is saved on.
    attrs = %{platform: "darwin", xcode_version: "27.2"}

    assert {:ok, %{snapshot: nil, template: "macos-bundle-27-xcode-27-2"} = source} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", attrs)

    :ok = ClaudeCodeSnapshots.request_mac_build(source)

    assert %DiskSnapshot{template: "macos-bundle-27-xcode-27-2"} =
             build = Repo.one!(from(d in DiskSnapshot, where: d.state == :building and d.platform == :darwin))

    build
    |> Ecto.Changeset.change(state: :ready, node_name: "node-a", template_tag: "sha-b27", workspace_gb: 80)
    |> Repo.update!()

    # The next Mac of that Xcode boots from it, with its workspace when it asked
    # for a smaller one; a larger one needs its own build.
    assert {:ok, %{snapshot: %DiskSnapshot{id: id}, workspace_gb: 80}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", attrs)

    assert id == build.id

    assert {:ok, %{snapshot: %DiskSnapshot{id: ^id}, workspace_gb: 80}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", Map.put(attrs, :workspace_gb, 80))

    assert {:ok, %{snapshot: nil, workspace_gb: 90}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", Map.put(attrs, :workspace_gb, 90))
  end

  test "a builder another admission of the account kept out is created on a later check", %{
    build: build,
    test_pid: test_pid
  } do
    stub(Sandboxes, :create_sandbox, fn account, attrs, opts ->
      call_original(Sandboxes, :create_sandbox, [account, attrs, opts])
    end)

    expect(Sandboxes, :create_sandbox, fn _account, _attrs, [id: id] when id == build.id ->
      {:error, :sandbox_account_busy}
    end)

    assert {:snooze, 60} = advance(build)
    assert %DiskSnapshot{state: :building} = Repo.get!(DiskSnapshot, build.id)

    stub_node(test_pid)
    assert {:snooze, 30} = advance(build)
    assert [{:create, _create}, {:exec, _start}] = node_calls()
  end

  test "a builder whose host CI took before its first command is replaced on a later check", %{
    build: build,
    test_pid: test_pid
  } do
    stub_node(test_pid)
    stub(Commands, :start, fn sandbox, params -> call_original(Commands, :start, [sandbox, params]) end)
    expect(Commands, :start, fn _sandbox, %{id: id} when id == build.id -> {:error, {:host_busy, :ci}} end)

    assert {:snooze, 60} = advance(build)
    assert %DiskSnapshot{state: :building} = Repo.get!(DiskSnapshot, build.id)
    assert [{:create, _create}, {:delete, _delete}] = node_calls()

    assert {:snooze, 30} = advance(build)
    assert [{:create, _create}, {:exec, _start}] = node_calls()
  end

  test "a paused builder whose resumed guest fails the first start is replaced once, and a fresh one's failure fails the build",
       %{build: build, test_pid: test_pid} do
    stub_node(test_pid)
    stub(Commands, :start, fn sandbox, params -> call_original(Commands, :start, [sandbox, params]) end)
    # The step that created the builder went away before starting the command.
    expect(Commands, :start, fn _sandbox, _params -> {:error, :timeout} end)
    assert {:snooze, 60} = advance(build)
    _calls = node_calls()
    Repo.update_all(from(s in Sandbox, where: s.id == ^build.id), set: [state: :paused])

    expect(Commands, :start, fn _sandbox, _params -> {:error, "guest returned no completion proof"} end)
    assert {:snooze, 60} = advance(build)
    assert %DiskSnapshot{state: :building} = Repo.get!(DiskSnapshot, build.id)
    assert [{:delete, _delete}] = node_calls()

    expect(Commands, :start, fn _sandbox, _params -> {:error, "guest returned no completion proof"} end)
    assert :ok = advance(build)
    assert [{:create, _create} | _delete] = node_calls()
    assert %DiskSnapshot{state: :failed} = Repo.get!(DiskSnapshot, build.id)
  end

  test "a finished build saves within its builder's disk reservation and waits while the node's filesystem is full", %{
    build: build,
    test_pid: test_pid
  } do
    stub_node(test_pid)
    assert {:snooze, 30} = advance(build)
    _calls = node_calls()
    finish_command(build, 0)

    template = %{name: "default", ready: true, tag: "sha-new", rootfs_bytes: 1}
    node = %{name: "node-a", templates: [template]}
    builder = Repo.get!(Sandbox, build.id)
    connect = fn disk -> stub(Nodes, :connected_nodes, fn -> [Map.put(node, :disk, disk)] end) end

    # No room on the filesystem: the finished builder stays, paused.
    connect.(%{available_bytes: 0})
    assert {:snooze, 60} = advance(build)
    assert [{:pause, _pause}, {:status, _status}] = node_calls()
    assert %DiskSnapshot{state: :building} = Repo.get!(DiskSnapshot, build.id)
    assert %Sandbox{state: :paused} = Repo.get!(Sandbox, build.id)

    # A budget that holds only the builder holds its snapshot, which
    # replaces it.
    connect.(%{budget_bytes: Capacity.disk_ceiling_bytes(builder, node)})
    assert :ok = advance(build)
    assert [{:status, _status}, {:save_disks, save}, {:delete, _delete}] = node_calls()
    assert %DiskSnapshot{state: :ready, repository: "acme/app"} = Repo.get!(DiskSnapshot, save.snapshot_id)
    refute Repo.get(Sandbox, build.id)
  end

  test "a failed script deletes the builder and keeps the script from building the repository for a while", %{
    agent_environment: agent_environment,
    build: build,
    test_pid: test_pid
  } do
    stub_node(test_pid, "npm ERR! missing script\n")
    assert {:snooze, 30} = advance(build)
    _calls = node_calls()

    finish_command(build, 1)
    assert :ok = advance(build)
    # The output tail is read for the log before the builder goes.
    assert [{:exec, _tail}, {:delete, _delete}] = node_calls()
    assert %DiskSnapshot{state: :failed} = Repo.get!(DiskSnapshot, build.id)

    sha = ClaudeCodeSnapshots.setup_sha256(@setup_script)
    assert {:error, :already_building} = DiskSnapshots.start_build(agent_environment, "acme/app", sha)
    # Another repository, or a fixed script, builds at once.
    assert {:ok, _build} = DiskSnapshots.start_build(agent_environment, "acme/web", sha)
    assert {:ok, _build} = DiskSnapshots.start_build(agent_environment, "acme/app", "fixed")

    Repo.update_all(from(s in DiskSnapshot, where: s.id == ^build.id),
      set: [updated_at: DateTime.add(DateTime.utc_now(:second), -61, :minute)]
    )

    DiskSnapshots.delete_expired()

    assert {:ok, %{state: "failed", stdout: "npm ERR! missing script\n", logs_available: true}} =
             RepositorySnapshotBuild.get(%{id: agent_environment.account_id}, build.id)

    assert {:ok, _build} = DiskSnapshots.start_build(agent_environment, "acme/app", sha)
  end

  test "a noisy failed build retains the end of its output after cleanup", %{
    build: build,
    agent_environment: environment,
    test_pid: test_pid
  } do
    output = String.duplicate("x", 1_048_600) <> "\nfinal setup failure\n"
    stub_node(test_pid, output)
    assert {:snooze, 30} = advance(build)
    _calls = node_calls()
    finish_command(build, 1)
    assert :ok = advance(build)
    assert {:ok, record} = RepositorySnapshotBuild.get(%{id: environment.account_id}, build.id)
    assert record.state == "failed"
    assert record.logs_truncated
    assert record.logs_available
    assert byte_size(record.stdout) == 1_048_576
    assert String.ends_with?(record.stdout, "\nfinal setup failure\n")

    Repo.delete!(environment)

    assert {:ok, %{agent_environment_id: nil, environment_name: name}} =
             RepositorySnapshotBuild.get(%{id: environment.account_id}, build.id)

    assert name == environment.name
  end

  test "a failed builder keeps partial output when final collection cannot reach its node", %{
    account: account,
    build: build,
    test_pid: test_pid
  } do
    stub_node(test_pid, "installing dependencies\n")
    assert {:snooze, 30} = advance(build)
    finish_command(build, 1)

    stub(Nodes, :call, fn
      "node-a", "exec", _args, _opts -> {:error, :node_disconnected}
      "node-a", "delete", _args, _opts -> {:ok, %{}}
    end)

    assert :ok = advance(build)

    assert {:ok,
            %{
              state: "failed",
              stdout: "installing dependencies\n",
              logs_available: true,
              logs_complete: false
            }} = RepositorySnapshotBuild.get(account, build.id)
  end

  test "final output is collected even if the builder paused before the next poll", %{
    account: account,
    build: build,
    test_pid: test_pid
  } do
    stub_node(test_pid, "setup succeeded\n")
    stub(Capacity, :admit, fn sandbox, _opts -> {:ok, sandbox} end)
    assert {:snooze, 30} = advance(build)
    finish_command(build, 0)
    {:ok, _paused} = Sandboxes.pause(Repo.get!(Sandbox, build.id))
    _calls = node_calls()
    assert :ok = advance(build)

    assert {:ok, %{state: "ready", stdout: "setup succeeded\n", logs_complete: true}} =
             RepositorySnapshotBuild.get(account, build.id)

    calls = node_calls()
    assert List.keymember?(calls, :resume, 0)
    assert List.keymember?(calls, :pause, 0)
    assert List.keymember?(calls, :save_disks, 0)
  end

  test "terminal history expires after 30 days but active builds are kept", %{account: account, build: build} do
    old = DateTime.add(DateTime.utc_now(:second), -31, :day)
    RepositorySnapshotBuild.finish(build.id, "failed")
    Repo.update_all(RepositorySnapshotBuild, set: [inserted_at: old])
    active_environment = agent_environment_fixture(account: account)
    {:ok, active} = DiskSnapshots.start_build(active_environment, "acme/active", "hash")
    Repo.update_all(from(b in RepositorySnapshotBuild, where: b.id == ^active.id), set: [inserted_at: old])
    RepositorySnapshotBuild.delete_expired()
    assert {:error, :not_found} = RepositorySnapshotBuild.get(account, build.id)
    assert {:ok, %{state: "building"}} = RepositorySnapshotBuild.get(account, active.id)
  end

  test "a build whose script changed is dropped with its builder", %{
    agent_environment: agent_environment,
    build: build,
    test_pid: test_pid
  } do
    stub_node(test_pid)
    assert {:snooze, 30} = advance(build)
    _calls = node_calls()

    {:ok, _updated} = Sandboxes.update_agent_environment(agent_environment, %{setup_script: "mise install\n"})
    assert :ok = advance(build)
    assert [{:delete, _delete}] = node_calls()
    refute Repo.get(DiskSnapshot, build.id)

    assert {:ok, %{state: "cancelled"}} =
             RepositorySnapshotBuild.get(%{id: agent_environment.account_id}, build.id)
  end

  test "a build stuck past its command's deadline is dropped with its builder", %{account: account, build: build} do
    sandbox_fixture(account: account, id: build.id, node_name: "node-a")

    Repo.update_all(from(s in DiskSnapshot, where: s.id == ^build.id),
      set: [inserted_at: DateTime.add(DateTime.utc_now(:second), -91, :minute)]
    )

    expect(Nodes, :call, fn "node-a", "delete", %{sandbox_id: id}, _opts when id == build.id -> {:ok, %{}} end)

    DiskSnapshots.delete_expired()
    refute Repo.get(DiskSnapshot, build.id)
    refute Repo.get(Sandbox, build.id)
  end

  test "a create whose host disconnected is retried rather than failing the build", %{build: build, test_pid: test_pid} do
    stub(Nodes, :call, fn "node-a", "create", _args, _opts -> {:error, :node_disconnected} end)
    assert {:snooze, 60} = advance(build)
    assert %DiskSnapshot{state: :building} = Repo.get!(DiskSnapshot, build.id)

    # The next step replaces the builder the create left behind and runs.
    stub_node(test_pid)
    assert {:snooze, 30} = advance(build)
    assert Repo.get(SandboxCommand, build.id)
    assert %DiskSnapshot{state: :building} = Repo.get!(DiskSnapshot, build.id)
  end

  test "a builder archived before its command started is replaced rather than failing the build", %{
    account: account,
    build: build,
    test_pid: test_pid
  } do
    sandbox_fixture(account: account, id: build.id, node_name: "node-a", state: :archived)

    stub_node(test_pid)
    assert {:snooze, 30} = advance(build)
    assert [{:delete, _delete}, {:create, _create}, {:exec, _start}] = node_calls()
    assert Repo.get(SandboxCommand, build.id)
    assert %DiskSnapshot{state: :building} = Repo.get!(DiskSnapshot, build.id)
  end

  test "a macOS snapshot in use is rebuilt once its default branch moves", %{
    account: account,
    agent_environment: agent_environment
  } do
    {:ok, _environment} =
      Sandboxes.update_agent_environment(agent_environment, %{macos_setup_script: "mise install && tuist generate\n"})

    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])

    stub(Nodes, :connected_nodes, fn ->
      [%{name: "node-a", disk: %{}, templates: [%{name: "macos", ready: true, tag: "sha-new", rootfs_bytes: 1}]}]
    end)

    # A ready snapshot of the current script, built from c1 an hour ago.
    {:ok, source} = ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin"})
    :ok = ClaudeCodeSnapshots.request_mac_build(source)
    snapshot = Repo.one!(from(d in DiskSnapshot, where: d.state == :building and d.platform == :darwin))

    snapshot
    |> Ecto.Changeset.change(
      state: :ready,
      node_name: "node-a",
      template_tag: "sha-new",
      commit_sha: "c1",
      inserted_at: DateTime.add(DateTime.utc_now(:second), -1, :hour)
    )
    |> Repo.update!()

    building = fn ->
      Repo.aggregate(from(d in DiskSnapshot, where: d.state == :building and d.platform == :darwin), :count)
    end

    # The branch moved, but no Mac used the snapshot.
    stub(GitHub.Client, :get_branch, fn _installation, "acme/app", "main" -> {:ok, %{"commit" => %{"sha" => "c2"}}} end)
    assert :ok = ClaudeCodeSnapshots.refresh_mac_snapshots()
    assert building.() == 0

    sandbox_fixture(account: account, platform: :darwin, template: "macos", repository: "acme/app")

    # In use, at the head: nothing to do.
    stub(GitHub.Client, :get_branch, fn _installation, "acme/app", "main" -> {:ok, %{"commit" => %{"sha" => "c1"}}} end)
    assert :ok = ClaudeCodeSnapshots.refresh_mac_snapshots()
    assert building.() == 0

    # In use, behind the head: rebuilt.
    stub(GitHub.Client, :get_branch, fn _installation, "acme/app", "main" -> {:ok, %{"commit" => %{"sha" => "c2"}}} end)
    assert :ok = ClaudeCodeSnapshots.refresh_mac_snapshots()
    assert building.() == 1
  end

  # GitHub's files for `repository`, by `{path, reference}`.
  defp stub_repository_files(repository, files) do
    stub(GitHub.Client, :get_repository_content, fn
      %{repository_full_handle: ^repository, token: "ghs_read"}, opts ->
        case Map.fetch(files, {opts[:path], opts[:reference]}) do
          {:ok, content} -> {:ok, %{path: opts[:path], content: content}}
          :error -> {:error, :not_found}
        end

      _other, _opts ->
        {:error, :not_found}
    end)
  end

  defp ready_committed_snapshot(account, age_hours) do
    {:ok, source} = ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin"})
    :ok = ClaudeCodeSnapshots.request_mac_build(source)

    from(d in DiskSnapshot, where: d.state == :building and d.platform == :darwin)
    |> Repo.one!()
    |> Ecto.Changeset.change(
      state: :ready,
      node_name: "node-a",
      template_tag: "sha-new",
      commit_sha: "c1",
      inserted_at: DateTime.add(DateTime.utc_now(:second), -age_hours, :hour)
    )
    |> Repo.update!()

    sandbox_fixture(account: account, platform: :darwin, template: "macos", repository: "acme/app")
    stub(GitHub.Client, :get_branch, fn _installation, "acme/app", "main" -> {:ok, %{"commit" => %{"sha" => "c2"}}} end)
  end

  defp darwin_builds do
    Repo.aggregate(from(d in DiskSnapshot, where: d.state == :building and d.platform == :darwin), :count)
  end

  test "a committed setup is not rebuilt for age or pushes unless a project schedules it", %{account: account} do
    project = project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])
    toml = ~s([sandbox.macos]\nprebuild = "bin/prebuild"\n)
    stub_repository_files("acme/app", %{{"tuist.toml", "HEAD"} => toml})

    stub(Nodes, :connected_nodes, fn ->
      [%{name: "node-a", disk: %{}, templates: [%{name: "macos", ready: true, tag: "sha-new", rootfs_bytes: 1}]}]
    end)

    # Seven hours old, in use and behind the default branch: a Linux
    # environment's snapshot would be rebuilt by both paths.
    ready_committed_snapshot(account, 7)
    {:ok, source} = ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin"})
    assert :ok = ClaudeCodeSnapshots.request_mac_build(source)
    assert :ok = ClaudeCodeSnapshots.refresh_mac_snapshots()
    assert darwin_builds() == 0

    # A weekly schedule is not due yet.
    {:ok, project} = Projects.update_project(project, %{sandbox_prebuild_interval_hours: 168})
    assert :ok = ClaudeCodeSnapshots.request_mac_build(source)
    assert :ok = ClaudeCodeSnapshots.refresh_mac_snapshots()
    assert darwin_builds() == 0

    # Every six hours is.
    {:ok, _project} = Projects.update_project(project, %{sandbox_prebuild_interval_hours: 6})
    assert :ok = ClaudeCodeSnapshots.refresh_mac_snapshots()
    assert darwin_builds() == 1
  end

  # 26.6 has its own image and 27.2 a bundle on each macOS release.
  defp stub_two_releases do
    stub(Tuist.Environment, :macos_sandbox_xcode_versions, fn -> ["26.6"] end)

    stub(Tuist.Environment, :macos_sandbox_bundles, fn ->
      [
        %{name: "bundle-27", os_version: "macos-26", xcode_versions: ["27.2"]},
        %{name: "bundle-27-macos-27", os_version: "macos-27", xcode_versions: ["27.2"]}
      ]
    end)

    templates =
      for name <- ~w(macos macos-xcode-26-6 macos-bundle-27-xcode-27-2 macos-bundle-27-macos-27-xcode-27-2),
          do: %{name: name, ready: true, tag: "sha-new", rootfs_bytes: 1}

    stub(Nodes, :connected_nodes, fn -> [%{name: "node-a", platform: "darwin", disk: %{}, templates: templates}] end)
  end

  test "a repository's pinned Xcode and macOS pick the image of its prebuilds and of Macs that name neither", %{
    account: account
  } do
    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])
    stub_two_releases()

    commit_tuist_toml(
      "acme/app",
      ~s([sandbox.macos]\nprebuild = "bin/prebuild"\nxcode = "27.2"\nos = "macos-27"\n)
    )

    # A Mac that names neither boots the pinned pair, and the row keeps the pin.
    assert {:ok, %{template: "macos-bundle-27-macos-27-xcode-27-2", agent_environment: setup}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin"})

    assert %{xcode_version: "27.2", os_version: "macos-27"} = setup

    # One that names an Xcode, a macOS or a template keeps its own choice: the
    # pin's macOS does not follow another Xcode.
    assert {:ok, %{template: "macos-xcode-26-6"}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin", xcode_version: "26.6"})

    assert {:ok, %{template: "macos"}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin", os_version: "macos-26"})

    assert {:ok, %{template: "macos"}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin", template: "macos"})

    assert {:ok, %{template: "macos-bundle-27-xcode-27-2"}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", %{
               platform: "darwin",
               xcode_version: "27.2",
               os_version: "macos-26"
             })

    # A prebuild started without either builds the pinned image, and one that
    # names a pair builds that one.
    assert {:ok, %{template: "macos-bundle-27-macos-27-xcode-27-2"}} =
             Query.run(:create_prebuild, account, %{"repository" => "acme/app"})

    assert {:ok, %{template: "macos-bundle-27-xcode-27-2"}} =
             Query.run(:create_prebuild, account, %{
               "repository" => "acme/app",
               "xcode_version" => "27.2",
               "os_version" => "macos-26"
             })

    # A pair no image serves is refused with the served ones.
    assert {:error, {:unserved_macos_version, "26.6", "macos-27"} = reason} =
             Query.run(:create_prebuild, account, %{
               "repository" => "acme/app",
               "xcode_version" => "26.6",
               "os_version" => "macos-27"
             })

    assert %{status: :bad_request, code: "invalid_request", message: message} = Query.error(reason)

    assert message ==
             "Xcode 26.6 is not served on macos-27. Served: macos-26 with Xcode 26.6, 27.2; macos-27 with Xcode 27.2."

    # A repository that drops the pin loses it on its row too.
    unpinned = %{prebuild: "bin/prebuild", boot: nil, xcode: nil, os: nil}

    assert %{id: id, xcode_version: nil, os_version: nil, macos_setup_script: script} =
             RepositorySetups.sync(account, "acme/app", unpinned)

    assert id == setup.id
    assert script == setup.macos_setup_script
  end

  test "a pin the server does not serve refuses the Mac instead of booting another toolchain", %{account: account} do
    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])
    stub_two_releases()
    commit_tuist_toml("acme/app", ~s([sandbox.macos]\nprebuild = "bin/prebuild"\nxcode = "26.6"\nos = "macos-27"\n))

    assert {:error, {:unserved_repository_toolchain, "26.6", "macos-27"}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin"})

    # The error names the file, since the caller chose nothing.
    assert {:error, reason} = Query.run(:create_prebuild, account, %{"repository" => "acme/app"})
    assert %{status: :bad_request, code: "invalid_request", message: message} = Query.error(reason)
    assert message =~ "The repository's tuist.toml pins Xcode 26.6 on macos-27 for its Macs"
    assert message =~ "Served: macos-26 with Xcode 26.6, 27.2; macos-27 with Xcode 27.2."

    # Naming a served Xcode still gets a Mac.
    assert {:ok, %{template: "macos-bundle-27-xcode-27-2"}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin", xcode_version: "27.2"})
  end

  test "a pinned Xcode the server does not serve refuses the Mac too", %{account: account} do
    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])
    stub_two_releases()
    commit_tuist_toml("acme/app", ~s([sandbox.macos]\nprebuild = "bin/prebuild"\nxcode = "25.0"\n))

    assert {:error, {:unserved_repository_toolchain, "25.0", nil}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin"})

    assert {:error, {:unserved_xcode_version, "25.1"}} =
             ClaudeCodeSnapshots.mac_source(account, "acme/app", %{platform: "darwin", xcode_version: "25.1"})
  end

  test "a schedule refreshes only the pinned image while the account uses Macs", %{
    account: account
  } do
    project = project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])
    stub_two_releases()
    toml = ~s([sandbox.macos]\nprebuild = "bin/prebuild"\nxcode = "27.2"\nos = "macos-27"\n)
    stub_repository_files("acme/app", %{{"tuist.toml", "HEAD"} => toml})
    {:ok, _project} = Projects.update_project(project, %{sandbox_prebuild_interval_hours: 6})

    # Seven-hour-old snapshots of the pinned image and of another Xcode's,
    # behind the default branch, and no Mac created from either.
    for attrs <- [%{platform: "darwin"}, %{platform: "darwin", xcode_version: "26.6"}] do
      {:ok, source} = ClaudeCodeSnapshots.mac_source(account, "acme/app", attrs)
      {:ok, build} = ClaudeCodeSnapshots.start_prebuild(account, "acme/app", :darwin, attrs[:xcode_version])
      assert build.template == source.template

      build
      |> Ecto.Changeset.change(
        state: :ready,
        node_name: "node-a",
        template_tag: "sha-new",
        commit_sha: "c1",
        inserted_at: DateTime.add(DateTime.utc_now(:second), -7, :hour)
      )
      |> Repo.update!()
    end

    stub(GitHub.Client, :get_branch, fn _installation, "acme/app", "main" -> {:ok, %{"commit" => %{"sha" => "c2"}}} end)

    # Neither a pin alone, another account's Mac, Linux activity, nor
    # remote execution should incur recurring Mac prebuild charges.
    sandbox_fixture(platform: :darwin)
    sandbox_fixture(account: account, platform: :linux)
    sandbox_fixture(account: account, platform: :darwin, purpose: :remote_execution)

    # A builder's commands must not keep its own account active either.
    pinned = Repo.one!(from(d in DiskSnapshot, where: d.template == "macos-bundle-27-macos-27-xcode-27-2"))
    sandbox_fixture(account: account, platform: :darwin, id: pinned.id, repository: "acme/app", template: pinned.template)

    old = DateTime.add(DateTime.utc_now(:second), -25, :hour)
    mac = sandbox_fixture(account: account, platform: :darwin, inserted_at: old, last_active_at: old)
    assert :ok = ClaudeCodeSnapshots.refresh_mac_snapshots()
    assert darwin_builds() == 0

    # Recent use of an older Mac, on a different repository and image,
    # resumes the account's pinned schedule without refreshing other images.
    mac
    |> Ecto.Changeset.change(last_active_at: DateTime.add(DateTime.utc_now(:second), -23, :hour))
    |> Repo.update!()

    assert :ok = ClaudeCodeSnapshots.refresh_mac_snapshots()

    assert [%DiskSnapshot{template: "macos-bundle-27-macos-27-xcode-27-2"}] =
             Repo.all(from(d in DiskSnapshot, where: d.state == :building and d.platform == :darwin))
  end

  test "a committed setup is rebuilt when its prebuild script changes, without a schedule", %{account: account} do
    project_fixture(account: account, vcs_connection: [repository_full_handle: "acme/app"])
    toml = ~s([sandbox.macos]\nprebuild = "bin/prebuild"\n)

    stub(Nodes, :connected_nodes, fn ->
      [%{name: "node-a", disk: %{}, templates: [%{name: "macos", ready: true, tag: "sha-new", rootfs_bytes: 1}]}]
    end)

    stub_repository_files("acme/app", %{
      {"tuist.toml", "HEAD"} => toml,
      {"bin/prebuild", "c1"} => "tuist generate\n",
      {"bin/prebuild", "HEAD"} => "tuist generate\n"
    })

    ready_committed_snapshot(account, 1)

    # The branch moved, the script did not.
    assert :ok = ClaudeCodeSnapshots.refresh_mac_snapshots()
    assert darwin_builds() == 0

    stub_repository_files("acme/app", %{
      {"tuist.toml", "HEAD"} => toml,
      {"bin/prebuild", "c1"} => "tuist generate\n",
      {"bin/prebuild", "HEAD"} => "tuist generate\nxcodebuild build\n"
    })

    assert :ok = ClaudeCodeSnapshots.refresh_mac_snapshots()
    assert darwin_builds() == 1
  end
end
