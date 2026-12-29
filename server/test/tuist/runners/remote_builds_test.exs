defmodule Tuist.Runners.RemoteBuildsTest do
  use TuistTestSupport.Cases.DataCase, async: true

  import Mimic

  alias Tuist.Authorization
  alias Tuist.GitHub
  alias Tuist.Repo
  alias Tuist.Runners.Allowance
  alias Tuist.Runners.APIJobs
  alias Tuist.Runners.APIJobs.Job
  alias Tuist.Runners.CacheVolumes.Identity
  alias Tuist.Runners.Dispatch
  alias Tuist.Runners.Jobs
  alias Tuist.Runners.Profile
  alias Tuist.Runners.RemoteBuilds
  alias Tuist.Runners.Workers.DeleteRemoteBuildSourceWorker
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Sandboxes.RepositorySetups
  alias Tuist.Storage
  alias TuistTestSupport.Fixtures.AccountsFixtures
  alias TuistTestSupport.Fixtures.ProjectsFixtures

  @sha "0123456789abcdef0123456789abcdef01234567"

  setup :verify_on_exit!

  setup do
    stub(GitHub.Client, :get_repository, fn _installation, "acme/app" ->
      {:ok, %{"id" => 4242, "full_name" => "acme/app", "default_branch" => "main"}}
    end)

    %{account: account} = AccountsFixtures.organization_fixture(preload: [:account])
    stub(Allowance, :exhausted?, fn _ -> false end)

    stub(Dispatch, :resolve_dispatch_target, fn _, [label] ->
      {:ok, %{pool_name: "pool-macos", requested_dispatch_label: label, platform: :macos, vcpus: 6, memory_gb: 14}}
    end)

    project =
      ProjectsFixtures.project_fixture(
        account_id: account.id,
        vcs_connection: [repository_full_handle: "acme/app"]
      )

    # Two macOS profiles, so profile selection by the pinned Xcode is observable.
    for {name, xcode} <- [{"a-old", "26.5"}, {"b-new", "27.1"}] do
      Repo.insert!(%Profile{
        account_id: account.id,
        name: name,
        platform: :macos,
        vcpus: 6,
        memory_gb: 14,
        xcode_version: xcode,
        os_version: "macos-26"
      })
    end

    %{account: account, project: project}
  end

  defp attrs(overrides \\ %{}),
    do: Map.merge(%{action: "build", scheme: "App", commit_sha: @sha, ref: "refs/heads/main"}, overrides)

  defp payload(job), do: job.workflow_job_id |> APIJobs.get_job() |> Map.fetch!(:payload) |> JSON.decode!()

  test "queues a build on the profile the repository pins and writes the script", %{project: project} do
    stub(RepositorySetups, :config, fn _, "acme/app", :remote ->
      {:ok,
       %{prebuild: nil, boot: "sandbox/macos-boot", prepare: "sandbox/macos-boot", xcode: "27.1", os: nil, caches: []}}
    end)

    assert {:ok, %Job{} = job, :created} = RemoteBuilds.create(project, attrs())
    assert job.repository == "acme/app"
    assert job.repository_url == "https://github.com/acme/app.git"
    assert job.name == "build App"

    payload = payload(job)
    assert payload["clone_token"] == nil
    assert payload["github_clone"]["repository"] == "app"
    assert payload["script"] =~ "./'sandbox/macos-boot'\n"
    # The prepare script's mise tools, tuist among them, reach the commands after it.
    assert payload["script"] =~
             ~s|eval "$(mise activate bash --shims)"\nfi\nexport PATH="$PATH:/opt/tuist/cli/bin"\n./'sandbox/macos-boot'|

    assert payload["script"] =~ "tuist_project_dir='.'\n"
    # The Xcode cache proxy runs before generation wires the compilation cache to it.
    assert payload["script"] =~
             ~s|(cd "$tuist_project_dir" && { tuist setup cache \|\| echo "Warning: the Xcode cache proxy could not start; building without the remote compilation cache." >&2; } && tuist_install && tuist_generate)|

    # A .build from tuist/install's cache volume installs with the action's flags, which its links need.
    assert payload["script"] =~
             ~s|tuist install --force-resolved-versions --scratch-path "$tuist_scratch" --cache-path "$tuist_scratch/dependency-cache" --cached-directory-materialization=symlink|

    # Focused on the scheme's target, as CI generates, so other targets come from the module cache.
    assert payload["script"] =~ "tuist generate 'App' --no-open"

    assert payload["script"] =~
             "tuist xcodebuild build -scheme 'App' -configuration 'Debug' -destination 'generic/platform=iOS Simulator' -derivedDataPath \"$tuist_derived_data\"\n"

    # Packages' macros and plugins run without someone trusting them in Xcode first.
    assert payload["script"] =~
             ~r/IDESkipMacroFingerprintValidation -bool YES\n.*IDESkipPackagePluginFingerprintValidation -bool YES\n.*tuist xcodebuild build/s

    # Checked out where GitHub's macOS runners check the repository out.
    assert payload["script"] =~ ~S(tuist_checkout="$HOME/work/"'app'/'app')
    assert payload["script"] =~ ~s("$tuist_bin" share "$tuist_app")

    assert Repo.get_by!(WorkflowJob, workflow_job_id: job.workflow_job_id).requested_dispatch_label ==
             Profile.prefix() <> "b-new"
  end

  test "generates a Tuist project in the directory of the workspace it builds", %{project: project} do
    stub(RepositorySetups, :config, fn _, _, :remote -> {:ok, nil} end)

    assert {:ok, job, :created} =
             RemoteBuilds.create(project, attrs(%{workspace: "apps/ios/App.xcworkspace"}))

    script = payload(job)["script"]
    assert script =~ "tuist_project_dir='apps/ios'\n"
    # The build itself runs from the repository root, where the path is relative to.
    assert script =~ "tuist xcodebuild build -workspace 'apps/ios/App.xcworkspace' -scheme 'App'"
  end

  test "quotes user values so they cannot run commands", %{project: project} do
    stub(RepositorySetups, :config, fn _, _, :remote -> {:ok, nil} end)

    assert {:ok, job, :created} =
             RemoteBuilds.create(
               project,
               attrs(%{action: "test", scheme: "App'; rm -rf ~; '", only_testing: ["AppTests/LoginTests"]})
             )

    script = payload(job)["script"]
    assert script =~ ~S(-scheme 'App'\''; rm -rf ~; '\''')

    assert script =~
             ~s(-destination "id=$device" -derivedDataPath "$tuist_derived_data" '-only-testing:AppTests/LoginTests')

    refute script =~ "macos-boot"
  end

  test "refuses paths outside the checkout and only_testing on builds", %{project: project} do
    stub(RepositorySetups, :config, fn _, _, :remote -> {:ok, nil} end)

    assert {:error, {:invalid, "workspace"}} = RemoteBuilds.create(project, attrs(%{workspace: "../x.xcworkspace"}))
    assert {:error, {:invalid, "only_testing"}} = RemoteBuilds.create(project, attrs(%{only_testing: ["A"]}))
    assert {:error, {:invalid, "scheme"}} = RemoteBuilds.create(project, attrs(%{scheme: "A\nB"}))
  end

  describe "Gradle builds" do
    # Organizations come with a default "linux" profile; a second one makes the choice observable.
    setup %{account: account} do
      Repo.insert!(%Profile{
        account_id: account.id,
        name: "linux-large",
        platform: :linux,
        vcpus: 4,
        memory_gb: 16,
        os_version: "ubuntu-24.04"
      })

      :ok
    end

    defp gradle_attrs(overrides \\ %{}),
      do:
        Map.merge(
          %{action: "gradle", arguments: [":app:assembleDebug"], commit_sha: @sha, cli_version: "4.221.0"},
          overrides
        )

    test "runs the wrapper on the first Linux profile, reads the Gradle cache and shares the APK", %{project: project} do
      stub(RepositorySetups, :config, fn _, "acme/app", :remote_linux -> {:ok, nil} end)

      assert {:ok, job, :created} = RemoteBuilds.create(project, gradle_attrs(%{directory: "android"}))
      assert job.name == "gradle :app:assembleDebug"
      script = payload(job)["script"]

      assert script =~
               ~S(tuist-cache-volume --key 'tuist-gradle' --path "$HOME"/'.gradle/caches' --path "$HOME"/'.gradle/wrapper')

      # The image's JDK when it has one, else the default release.
      assert script =~ "if ! command -v java >/dev/null 2>&1; then\n"
      assert script =~ "/temurin17-binaries/releases/download/jdk-17."
      assert script =~ "cd 'android'\n"
      assert script =~ "./gradlew ':app:assembleDebug'\n"
      assert script =~ "tuist_version='4.221.0'\n"
      assert script =~ ~s("$tuist_bin" share "$tuist_apk")
      # No xcodebuild, Tuist generation or macOS caches.
      refute script =~ "xcodebuild"
      refute script =~ "tuist-runner-cache activate"

      assert Repo.get_by!(WorkflowJob, workflow_job_id: job.workflow_job_id).requested_dispatch_label ==
               Profile.prefix() <> "linux"

      remote_build = RemoteBuilds.get(project.account_id, job.workflow_job_id)
      assert {remote_build.action, remote_build.scheme} == {"gradle", ":app:assembleDebug"}
    end

    @tag :tmp_dir
    test "never unpacks a JDK that does not match its pinned checksum", %{tmp_dir: tmp_dir} do
      script =
        RemoteBuilds.gradle_script(
          %{directory: ".", arguments: ["test"], preview: false},
          %{prepare: nil, caches: [], java: "21"},
          "acme/app"
        )

      # The job's JDK step alone, with a curl that writes something else.
      [step] = Regex.run(~r/^if true; then\n.*?^java -version[^\n]*\n/ms, script)

      File.write!(Path.join(tmp_dir, "curl"), ~S"""
      #!/bin/sh
      while [ "$1" != -o ]; do shift; done
      echo tampered > "$2"
      """)

      File.chmod!(Path.join(tmp_dir, "curl"), 0o755)

      assert {output, 1} =
               System.cmd("bash", ["-c", "set -eo pipefail\n" <> step],
                 env: [{"HOME", tmp_dir}, {"TMPDIR", tmp_dir}, {"PATH", tmp_dir <> ":" <> System.get_env("PATH")}],
                 stderr_to_stdout: true
               )

      assert output =~ "could not be verified against the checksum"
      refute File.exists?(Path.join(tmp_dir, ".cache"))
    end

    test "follows [remote.linux] and quotes arguments", %{project: project} do
      stub(RepositorySetups, :config, fn _, _, :remote_linux ->
        {:ok, %{prebuild: nil, boot: nil, prepare: "bin/prepare", caches: [], profile: "linux-large", java: "21"}}
      end)

      assert {:ok, job, :created} =
               RemoteBuilds.create(project, gradle_attrs(%{arguments: ["test", "-Pa='; rm -rf ~"], preview: false}))

      script = payload(job)["script"]
      assert script =~ "/temurin21-binaries/releases/download/jdk-21."
      refute script =~ "command -v java"
      # Adoptium's API picks the release and sends no checksum.
      refute script =~ "api.adoptium.net"
      assert script =~ "./'bin/prepare'\n"
      assert script =~ ~S(./gradlew 'test' '-Pa='\''; rm -rf ~')
      refute script =~ "tuist share"

      assert Repo.get_by!(WorkflowJob, workflow_job_id: job.workflow_job_id).requested_dispatch_label ==
               Profile.prefix() <> "linux-large"

      stub(RepositorySetups, :config, fn _, _, :remote_linux ->
        {:ok, %{prebuild: nil, boot: nil, prepare: nil, caches: [], profile: "missing", java: nil}}
      end)

      assert {:error, :no_linux_profile} = RemoteBuilds.create(project, gradle_attrs())

      stub(RepositorySetups, :config, fn _, _, :remote_linux ->
        {:ok, %{prebuild: nil, boot: nil, prepare: nil, caches: [], profile: nil, java: "15"}}
      end)

      assert {:error, :unsupported_java} = RemoteBuilds.create(project, gradle_attrs())
      assert RemoteBuilds.error_message(:unsupported_java) =~ "Use one of 8, 11, 16,"
      assert {:error, {:invalid, "arguments"}} = RemoteBuilds.create(project, gradle_attrs(%{arguments: []}))
      assert {:error, {:invalid, "directory"}} = RemoteBuilds.create(project, gradle_attrs(%{directory: "../x"}))
    end
  end

  test "needs a profile matching the pin and a connected repository", %{account: account, project: project} do
    stub(RepositorySetups, :config, fn _, _, :remote -> {:ok, %{prebuild: nil, boot: nil, xcode: "28.0", os: nil}} end)
    assert {:error, :no_macos_profile} = RemoteBuilds.create(project, attrs())

    unconnected = ProjectsFixtures.project_fixture(account_id: account.id)
    assert {:error, :repository_not_connected} = RemoteBuilds.create(unconnected, attrs())
  end

  test "mints a read-only clone token for the repository when a runner claims the job", %{
    account: account,
    project: project
  } do
    stub(RepositorySetups, :config, fn _, _, :remote -> {:ok, nil} end)
    {:ok, job, :created} = RemoteBuilds.create(project, attrs())

    expect(GitHub.App, :create_scoped_installation_token, fn installation, ["app"], %{"contents" => "read"} ->
      assert installation.account_id == account.id
      {:ok, %{token: "ghs_scoped", expires_at: DateTime.utc_now()}}
    end)

    assert {:ok, acquisition} = APIJobs.mint_acquisition(account.id, job.workflow_job_id)
    assert acquisition["clone_token"] == "ghs_scoped"
    assert acquisition["clone_username"] == "x-access-token"
    refute Map.has_key?(acquisition, "github_clone")

    stub(GitHub.App, :create_scoped_installation_token, fn _, _, _ -> {:error, "boom"} end)
    assert {:error, :clone_token_unavailable} = APIJobs.mint_acquisition(account.id, job.workflow_job_id)
  end

  test "attaches the listed CI caches and records the repository and patch", %{project: project} do
    stub(RepositorySetups, :config, fn _, _, :remote ->
      {:ok,
       %{
         prebuild: nil,
         boot: nil,
         prepare: nil,
         xcode: nil,
         os: nil,
         caches: [%{key: "spm", paths: ["Tuist/.build", "~/Library/Caches/org.swift.swiftpm"], size: "30gb"}]
       }}
    end)

    source_id = Ecto.UUID.generate()
    {:ok, job, :created} = RemoteBuilds.create(project, attrs(%{source_id: source_id, preview: false}))
    script = payload(job)["script"]

    assert script =~
             ~S(tuist-cache-volume --key 'spm' --path "$PWD"/'Tuist/.build' --path "$HOME"/'Library/Caches/org.swift.swiftpm' --size '30gb')

    assert script =~ "tuist-runner-cache activate"
    assert script =~ "git apply --binary"
    refute script =~ "tuist share"

    remote_build = RemoteBuilds.get(project.account_id, job.workflow_job_id)
    assert remote_build.repository_id == 4242
    assert remote_build.source_id == source_id
    assert {:error, {:invalid, "source_id"}} = RemoteBuilds.create(project, attrs(%{source_id: "../x"}))
  end

  test "hands the claiming runner a token that only uploads the project's previews, replacing an earlier claim's",
       %{account: account, project: project} do
    stub(RepositorySetups, :config, fn _, _, :remote -> {:ok, nil} end)
    stub(GitHub.App, :create_scoped_installation_token, fn _, _, _ -> {:ok, %{token: "ghs", expires_at: nil}} end)
    {:ok, job, :created} = RemoteBuilds.create(project, attrs(%{source_id: Ecto.UUID.generate()}))

    assert {:ok, first} = APIJobs.mint_acquisition(account.id, job.workflow_job_id)
    assert "tuist_" <> _ = first["secrets"]["TUIST_TOKEN"]
    assert is_binary(first["secrets"]["TUIST_REMOTE_BUILD_SOURCE_URL"])
    assert first["env"]["TUIST_REMOTE_BUILD_PROJECT"] == "#{account.name}/#{project.name}"

    first_token_id = RemoteBuilds.get(account.id, job.workflow_job_id).token_id
    {:ok, token} = Tuist.Accounts.account_token(first["secrets"]["TUIST_TOKEN"])
    assert token.id == first_token_id

    assert Enum.sort(token.scopes) ==
             [
               "account:cache:read",
               "project:builds:write",
               "project:cache:read",
               "project:previews:write",
               "project:runs:write",
               "project:tests:write"
             ]

    assert Enum.map(token.account_token_projects, & &1.project_id) == [project.id]

    subject = Tuist.Authentication.authenticated_subject(first["secrets"]["TUIST_TOKEN"])
    assert Authorization.authorize(:test_update, subject, project) == :ok
    assert Authorization.authorize(:test_quarantine, subject, project) == {:error, :forbidden}

    assert {:ok, second} = APIJobs.mint_acquisition(account.id, job.workflow_job_id)
    assert second["secrets"]["TUIST_TOKEN"] != first["secrets"]["TUIST_TOKEN"]
    assert {:error, _} = Tuist.Accounts.account_token(first["secrets"]["TUIST_TOKEN"])
  end

  test "reads the repository's CI cache volumes without saving them", %{account: account, project: project} do
    stub(RepositorySetups, :config, fn _, _, :remote -> {:ok, nil} end)
    {:ok, job, :created} = RemoteBuilds.create(project, attrs())
    row = Repo.get_by!(WorkflowJob, workflow_job_id: job.workflow_job_id)

    assert {:ok, %{repository_id: 4242, trusted: false, writer_branch: nil}} =
             Identity.resolve(row)

    {:ok, other, :created} =
      APIJobs.create_job(account, %{
        profile: "a-old",
        repository_url: "https://github.com/acme/app.git",
        commit_sha: @sha,
        script: "true"
      })

    other_row = Repo.get_by!(WorkflowJob, workflow_job_id: other.workflow_job_id)
    assert {:error, :unavailable} = Identity.resolve(other_row)
  end

  test "a running remote build attaches CI's volume of the repository and cannot publish it", %{
    account: account,
    project: project
  } do
    stub(RepositorySetups, :config, fn _, _, :remote -> {:ok, nil} end)
    stub(Tuist.Environment, :runner_cache_volumes_enabled?, fn :macos -> true end)
    {:ok, job, :created} = RemoteBuilds.create(project, attrs())

    WorkflowJob
    |> Repo.get_by!(workflow_job_id: job.workflow_job_id)
    |> Ecto.Changeset.change(status: "running")
    |> Repo.update!()

    Repo.insert!(%Tuist.Runners.RunnerSession{
      account_id: account.id,
      workflow_job_id: job.workflow_job_id,
      executed_workflow_job_id: job.workflow_job_id,
      fleet_name: "pool-macos",
      pod_name: "mac-pod",
      node_name: "mac-node",
      platform: :macos,
      vcpus: 6,
      memory_gb: 14,
      billing_multiplier: 10_000,
      started_at: DateTime.utc_now()
    })

    assert {:ok, use} =
             Tuist.Runners.CacheVolumes.allocate(%{
               "pod_name" => "mac-pod",
               "pod_uid" => "mac-uid",
               "node_name" => "mac-node",
               "key" => "spm",
               "architecture" => "arm64",
               "uid" => 501
             })

    refute use.can_publish
    volume = Repo.get!(Tuist.Runners.CacheVolumes.Volume, Repo.get!(Tuist.Runners.CacheVolumes.Usage, use.id).volume_id)
    assert {volume.provider, volume.scope_id, volume.repository_id} == {"github", "4242", 4242}
  end

  describe "an uploaded commit" do
    setup %{account: account} do
      # The GitHub App cannot read a private repository's contents, so an
      # uploaded build never asks it to.
      reject(&RepositorySetups.config/3)
      reject(&GitHub.App.create_scoped_installation_token/3)
      {:ok, source} = RemoteBuilds.create_source(account)
      %{source: source}
    end

    test "is checked out instead of a clone, with the uploaded tuist.toml and the account's secrets", %{
      account: account,
      project: project,
      source: source
    } do
      assert source.bundle_upload_url != source.upload_url

      admin = AccountsFixtures.user_fixture()
      organization = Repo.get!(Tuist.Accounts.Organization, account.organization_id)
      Tuist.Accounts.add_user_to_organization(admin, organization, role: :admin)
      actor = Tuist.Secrets.actor(admin, :api)
      {:ok, vault} = Tuist.Secrets.create_vault(account, "packages", actor)
      {:ok, _} = Tuist.Secrets.put_secret(vault, "GITHUB_PACKAGES_TOKEN", "ghp_private", actor)
      {:ok, _} = Tuist.Secrets.connect(vault, "remote_builds", project.name, actor)

      config = """
      [sandbox.macos]
      xcode = "27.1"

      [remote.macos]
      prepare = "scripts/remote-prepare"
      """

      {:ok, job, :created} =
        RemoteBuilds.create(
          project,
          attrs(%{
            source_id: source.source_id,
            source_bundle: true,
            config: config,
            created_by_user_id: admin.id,
            receives_secrets: true
          })
        )

      assert Repo.get_by!(WorkflowJob, workflow_job_id: job.workflow_job_id).requested_dispatch_label ==
               Profile.prefix() <> "b-new"

      assert payload(job)["script"] =~ "./'scripts/remote-prepare'\n"
      refute Map.has_key?(payload(job), "github_clone")

      assert {:ok, acquisition} = APIJobs.mint_acquisition(account.id, job.workflow_job_id)
      assert acquisition["clone_token"] == nil
      assert acquisition["source_url"] =~ "runner-remote-builds/#{account.id}/#{source.source_id}.bundle"
      assert acquisition["secrets"]["TUIST_REMOTE_BUILD_SOURCE_URL"] =~ "#{source.source_id}.patch"
      assert acquisition["secrets"]["GITHUB_PACKAGES_TOKEN"] == "ghp_private"
      assert "tuist_" <> _ = acquisition["secrets"]["TUIST_TOKEN"]
    end

    test "refuses an invalid tuist.toml and a bundle without a source", %{project: project, source: source} do
      assert {:error, :invalid_repository_config} =
               RemoteBuilds.create(
                 project,
                 attrs(%{source_id: source.source_id, source_bundle: true, config: "[sandbox.macos]\nxcode = 27"})
               )

      assert {:error, {:invalid, "source_bundle"}} = RemoteBuilds.create(project, attrs(%{source_bundle: true}))
    end

    test "deletes the bundle with the patch", %{account: account, project: project, source: source} do
      {:ok, job, :created} =
        RemoteBuilds.create(project, attrs(%{source_id: source.source_id, source_bundle: true, config: ""}))

      test_pid = self()

      stub(Storage, :delete_objects, fn keys, _actor ->
        send(test_pid, {:deleted, keys})
        :ok
      end)

      {:ok, _completed} = Jobs.complete(job.workflow_job_id, "success")
      Oban.drain_queue(queue: :default)

      prefix = "runner-remote-builds/#{account.id}/#{source.source_id}"
      assert_received {:deleted, keys}
      assert keys == [prefix <> ".patch", prefix <> ".bundle"]
    end
  end

  describe "the uploaded patch" do
    setup %{account: account, project: project} do
      stub(RepositorySetups, :config, fn _, _, :remote -> {:ok, nil} end)
      {:ok, source} = RemoteBuilds.create_source(account)
      {:ok, job, :created} = RemoteBuilds.create(project, attrs(%{source_id: source.source_id}))

      test_pid = self()

      stub(Storage, :delete_objects, fn keys, actor ->
        for key <- keys, do: send(test_pid, {:deleted, key, actor.id})
        :ok
      end)

      %{job: job, key: "runner-remote-builds/#{account.id}/#{source.source_id}.patch"}
    end

    test "is deleted once its job completes, and not before", %{account: account, job: job, key: key} do
      Oban.drain_queue(queue: :default)
      refute_received {:deleted, ^key, _}

      {:ok, _completed} = Jobs.complete(job.workflow_job_id, "success")
      Oban.drain_queue(queue: :default)

      account_id = account.id
      assert_received {:deleted, ^key, ^account_id}
    end

    test "is deleted once no job could still apply it, even when no build used it", %{account: account} do
      {:ok, %{source_id: source_id}} = RemoteBuilds.create_source(account)
      key = RemoteBuilds.source_key(account.id, source_id)

      # The upload window, a day in the queue and the job's timeout have to pass first.
      assert_enqueued(
        worker: DeleteRemoteBuildSourceWorker,
        args: %{account_id: account.id, source_id: source_id},
        scheduled_at: {DateTime.add(DateTime.utc_now(), 26 * 60 * 60 + 600, :second), delta: 60}
      )

      Oban.drain_queue(queue: :default, with_scheduled: true)

      account_id = account.id
      assert_received {:deleted, ^key, ^account_id}
    end

    test "is kept for a build queued after its upload's retention began, until the build's own passes", %{
      account: account,
      job: job,
      key: key
    } do
      account_id = account.id
      source_id = Path.basename(key, ".patch")

      # The reservation's deletion leaves it to the build that applies it.
      assert :ok =
               perform_job(DeleteRemoteBuildSourceWorker, %{
                 account_id: account_id,
                 source_id: source_id,
                 unless_used: true
               })

      refute_received {:deleted, ^key, _}

      # The build's own deletion is counted from the build: a day in the queue,
      # the job's timeout and an hour.
      assert_enqueued(
        worker: DeleteRemoteBuildSourceWorker,
        args: %{account_id: account_id, source_id: source_id},
        scheduled_at: {DateTime.add(job.inserted_at, 26 * 60 * 60, :second), delta: 60}
      )

      Oban.drain_queue(queue: :default, with_scheduled: true)
      assert_received {:deleted, ^key, ^account_id}
    end

    test "cannot be applied by a second build", %{project: project, key: key} do
      source_id = Path.basename(key, ".patch")

      assert {:error, {:invalid, "source_id"}} =
               RemoteBuilds.create(project, attrs(%{source_id: source_id, idempotency_key: "another"}))
    end

    test "is deleted with its project", %{account: account, project: project, key: key} do
      Tuist.Projects.delete_project(project)
      Oban.drain_queue(queue: :default)

      account_id = account.id
      assert_received {:deleted, ^key, ^account_id}
    end
  end
end
