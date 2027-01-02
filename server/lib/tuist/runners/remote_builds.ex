defmodule Tuist.Runners.RemoteBuilds do
  @moduledoc """
  Remote builds: what `tuist xcodebuild build|test --remote` and
  `tuist gradle --remote` submit.

  A remote build is an API runner job (`Tuist.Runners.APIJobs`). An Apple
  build or test runs on one of the account's macOS runner profiles: the one
  whose Xcode (and macOS, when pinned) matches the repository's
  `[sandbox.macos]` table, or the first by name when the table pins none. A
  Gradle build (action `gradle`) runs on the Linux profile `[remote.linux]`
  names, or the first by name that runs Tuist's image, which carries the
  Android SDK (`gradle_script/3`). The caller never sends a script. The server
  writes it from the request, and `runner_remote_builds`
  (`RemoteBuilds.RemoteBuild`) records what the job adds to an API job; a
  Gradle build keeps its command line in `scheme`.

  The job checks out a commit at the path CI checks it out at, applies the
  working-tree patch the CLI uploaded (`create_source/1`), and attaches the
  project's connected GitHub repository's CI
  cache volumes: Tuist's Xcode and module caches and the keys
  `[[remote.macos.caches]]` lists. It reads them and never saves them
  (`CacheVolumes.Identity`), since the patch is unreviewed. It then runs the
  `[remote.macos] prepare` script (`[sandbox.macos] boot` by default),
  `tuist install` and `tuist generate` for a Tuist project (in the directory of
  the workspace or project the build names), and
  `tuist xcodebuild`. A build whose product is an app is shared as a Preview,
  private and without notifications (`preview_upload/1`).

  The CLI uploads the commit too, as a Git bundle of it alone, and sends the
  repository's `tuist.toml`, so a build never reads the repository through
  the GitHub App, whose permissions do not include its contents. Builds from
  CLIs that predate the upload clone the pushed commit with an installation
  token and read `tuist.toml` from the default branch.

  The account token that uploads the Preview, the URLs the source downloads
  from, the secrets of the project's vaults (`Tuist.Secrets`) and, for a
  clone, the clone token are added when a runner claims the job
  (`put_acquisition/2`), because a job can wait in the queue longer than
  those tokens live.

  The upload is customer source, so it is deleted once its job completes
  (`job_completed/1`), with its project (`delete_project_sources/1`) and
  account (`source_prefix/1`), and in any case once no job could still apply
  it, which also removes an upload no build used.
  """

  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.AppBuilds
  alias Tuist.AppBuilds.AppBuild
  alias Tuist.AppBuilds.Preview
  alias Tuist.Authorization
  alias Tuist.Authorization.Checks, as: AuthorizationChecks
  alias Tuist.Checks
  alias Tuist.Environment
  alias Tuist.GitHub.Client, as: GitHubClient
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.Runners.APIJobs
  alias Tuist.Runners.Profile
  alias Tuist.Runners.RemoteBuilds.RemoteBuild
  alias Tuist.Runners.Workers.DeleteRemoteBuildSourceWorker
  alias Tuist.Sandboxes.RepositorySetups
  alias Tuist.Secrets
  alias Tuist.Storage
  alias Tuist.VCS.GitHubAppInstallation

  @actions ~w(build test)
  @max_gradle_arguments 100
  # Temurin's feature release when `[remote.linux]` pins none and the image
  # has no JDK: every Android Gradle Plugin since 7.0 runs on it.
  @default_java "17"
  # The Temurin release each `[remote.linux] java` installs, with the SHA-256
  # of its x64 and aarch64 Linux JDK archives. Pinned here, so neither
  # Adoptium's API nor a replaced release asset can change what a build runs.
  # To bump one, compare the archives' hashes with the ESUM values in the
  # history of Docker Hub's eclipse-temurin image for that release. A signature
  # is not enough: Adoptium's signing key may have leaked on 2026-12-24.
  @jdks %{
    "8" =>
      {"jdk8u514-b01", "27eda854481d20806d918b30cdd417c6bed4fd15882e24f3595dc8ae7fb5d095",
       "41e3284f630ba8d3543e7f7395ae433406bedff926c23ce70a97373aa8930f92"},
    "11" =>
      {"jdk-11.0.33.1+1", "3119b6dd17543e8e61fd0186f9325414bf2601270bf1edf8a314b9a51c5fb89d",
       "275b8e9f4c8892d6cbe1a2009e39124d46f8a22944c9b5722c81edd327947692"},
    "16" =>
      {"jdk-16.0.2+7", "323d6d7474a359a28eff7ddd0df8e65bd61554a8ed12ef42fd9365349e573c2c",
       "cb77d9d126f97898dfdc8b5fb694d1e0e5d93d13a0a6cb2aeda76f8635384340"},
    "17" =>
      {"jdk-17.0.21.1+2", "0b0ac5eab6db6abaec68c9913bcddb31321e5da411c45073d520d9c125e6f7b4",
       "1d808f4b558e9de63d8ba3ead21ffc8b9de204894eff3c19d52c1480aa17cc58"},
    "18" =>
      {"jdk-18.0.2.1+1", "7d6beba8cfc0a8347f278f7414351191a95a707d46b6586e9a786f2669af0f8b",
       "262be608e266fd76d7496af83b2832be853c3aaf7460d6a4da198cd40db74553"},
    "19" =>
      {"jdk-19.0.2+7", "3a3ba7a3f8c3a5999e2c91ea1dca843435a0d1c43737bd2f6822b2f02fc52165",
       "1c4be9aa173cb0deb0d215643d9509c8900e5497290b29eee4bee335fa57984f"},
    "20" =>
      {"jdk-20.0.2+9", "3d91842e9c172967ac397076523249d05a82ead51b0006838f5f0315ad52222c",
       "b475bcc23db0bd618c815bb8f11d8e084dc58288ea3bcdf4e7f389ed41c89f56"},
    "21" =>
      {"jdk-21.0.13.1+2", "bb8a93f9ae6e7a693b2b721e85dbeff26ae1a77447985a8d7afcdd9c7cf6222e",
       "8c72816a6b308842d5ed1f13e5826b69c567da4784f7238d7e800efa71fe54b1"},
    "22" =>
      {"jdk-22.0.2+9", "05cd9359dacb1a1730f7c54f57e0fed47942a5292eb56a3a0ee6b13b87457a43",
       "dac62747b5158c4bf4c4636432e3bdb9dea47f80f0c9d1d007f19bd5483b7d29"},
    "23" =>
      {"jdk-23.0.2+7", "870ac8c05c6fe563e7a3878a47d0234b83c050e83651d2c47e8b822ec74512dd",
       "fb43ae1202402842559cb6223886ec1663b90ffbec48479abbcb92c92c9012eb"},
    "24" =>
      {"jdk-24.0.2+12", "aea1cc55e51cf651c85f2f00ad021603fe269c4bb6493fa97a321ad770c9b096",
       "6f8725d186d05c627176db9c46c732a6ef3ba41d9e9b3775c4727fc8ac642bb2"},
    "25" =>
      {"jdk-25.0.5.1+2", "760f91b22c3efc9bd1b64ff950598231be82928cc807e30691a0e7a2995a62c0",
       "c37879e0d08eeb1baa69fcbb7758cd455b7b1c0ceab1e2a136ccb1713c530984"},
    "26" =>
      {"jdk-26.0.2.1+1", "451c12e68747bcfa2fb5a2c16b00483fedb9fa6d77bc962d30957f76ac17044d",
       "9f6ad9856a7dd880061adaf88db3c4da0642113d59b7960a892f0e551c0c948c"},
    "27" =>
      {"jdk-27.0.1.1+4", "005e57ee860978acfeeff1be2b30f770664fe2b941e9b803c61c76992086d107",
       "fc6986815165fc9506eb6a01ace00942f5c91c993102355ab01cea3e2de9736d"}
  }
  @cli_version ~r"\A[0-9]+\.[0-9]+\.[0-9]+(-[0-9A-Za-z.]+)?\z"
  @default_configuration "Debug"
  @build_destination "generic/platform=iOS Simulator"
  @timeout_minutes 60
  @max_value_bytes 255
  @max_only_testing 100
  @max_config_bytes 64 * 1024
  @source_upload_seconds 600
  # How long a queued build can still apply its patch: a day in the queue
  # (`APIJobs`' queue TTL) and the job's timeout, with an hour to spare. An
  # upload no build uses is deleted this long after its upload window.
  @build_source_retention_seconds 24 * 60 * 60 + @timeout_minutes * 60 + 60 * 60
  @source_retention_seconds @source_upload_seconds + @build_source_retention_seconds
  # The account token outlives the job's timeout by the time a Preview
  # upload of a large app can take after it.
  @token_grace_minutes 30

  # The newest iOS runtime's first available iPhone, so a test without a
  # destination runs on what the image has rather than a device name that
  # changes with every Xcode. `simctl list` prints runtimes oldest first.
  @default_test_device """
  device=$(xcrun simctl list devices available | awk '/^-- iOS /{section=1; found=0; next} /^-- /{section=0; next} section && !found && /iPhone/ && match($0, /\\([0-9A-F-]+\\)/) {udid=substr($0, RSTART + 1, RLENGTH - 2); found=1} END {print udid}')
  if [ -z "$device" ]; then
    echo "No available iPhone simulator on this image. Pass a destination." >&2
    exit 1
  fi
  # On a VM that just started, xcodebuild can find CoreSimulator's runtimes not
  # yet loaded and fail to reach the test runner. Booting and waiting first
  # leaves xcodebuild a ready simulator; if it won't boot, xcodebuild reports why.
  xcrun simctl bootstatus "$device" -b >/dev/null || true
  """

  # Tuist's own volumes, as the module-cache and xcode-cache actions attach
  # them, start attaching beside the repository's volumes (`attach_caches/1`):
  # a host answers each request in about a second, but a macOS 27 guest can
  # wait most of its 30 seconds for a hot-plugged disk to appear, and attaching
  # one after another added those waits up. A cache problem never fails the
  # build.
  @runner_caches """
  tuist_cache_envs=$(mktemp -d)
  if command -v tuist-runner-cache >/dev/null 2>&1; then
    for tuist_cache_kind in xcode module; do
      (
        if tuist-runner-cache activate "$tuist_cache_kind" >"$tuist_cache_envs/$tuist_cache_kind"; then
          echo "Attached the $tuist_cache_kind cache"
        else
          rm -f "$tuist_cache_envs/$tuist_cache_kind"
          echo "Warning: the $tuist_cache_kind cache could not be attached; building without it." >&2
        fi
      ) &
    done
    unset tuist_cache_kind
  fi
  """

  # Waits for every attach and exports the runner caches' environment.
  @export_runner_caches """
  wait
  for tuist_cache_file in "$tuist_cache_envs"/*; do
    [ -f "$tuist_cache_file" ] || continue
    while IFS= read -r tuist_cache_line; do
      case "$tuist_cache_line" in
        [A-Z_]*=*) export "$tuist_cache_line" ;;
      esac
    done <"$tuist_cache_file"
  done
  rm -rf "$tuist_cache_envs"
  unset tuist_cache_envs tuist_cache_file tuist_cache_line
  """

  # The uploaded working-tree patch, a binary `git diff` against the commit.
  # `tuist_source_fingerprint` names the commit plus the patch, for the Preview.
  @apply_source """
  tuist_source_fingerprint=$(git rev-parse --short=12 HEAD)
  if [ -n "${TUIST_REMOTE_BUILD_SOURCE_URL:-}" ]; then
    tuist_patch=$(mktemp)
    curl -fsSL --retry 3 "$TUIST_REMOTE_BUILD_SOURCE_URL" -o "$tuist_patch"
    if [ -s "$tuist_patch" ]; then
      git apply --binary --whitespace=nowarn "$tuist_patch"
      echo "Applied the local changes ($(git status --porcelain | wc -l | tr -d ' ') files)"
      tuist_source_fingerprint=$({ git rev-parse HEAD; cat "$tuist_patch"; } | git hash-object --stdin | cut -c1-12)
    fi
    rm -f "$tuist_patch"
    unset tuist_patch
  fi
  # A new presigned URL every job; left set, it would key Tuist's manifest
  # caches to this job alone.
  unset TUIST_REMOTE_BUILD_SOURCE_URL
  """

  @doc """
  Queues a remote build or test of `project` at a commit.

  A Gradle build takes `action` `gradle`, `arguments` (what the job passes to
  the Gradle wrapper), optionally `directory` (the wrapper's directory,
  relative to the repository root) and `cli_version` (the Tuist release that
  shares its APK), and the source, config, `preview` and who-queued-it
  fields below. Otherwise `attrs` takes `action` (`build` or `test`), `scheme`, `commit_sha`, and
  optionally `ref`, `configuration` (Debug by default), `destination`,
  `workspace` or `project_path` (a path relative to the repository root),
  `only_testing` (test only), `source_id` (from `create_source/1`),
  `source_bundle` (true when the source includes the commit's bundle, which
  the job checks out instead of cloning), `config` (the repository's
  `tuist.toml`, read from GitHub when absent), `preview` (false skips the
  Preview) and `idempotency_key`, and who queued
  it: `created_by_user_id`, `created_by_token_id`, `created_by_connection` and
  `receives_secrets`, true only when an administrator's own sign-in did, not an
  agent or a token.

  Returns what `APIJobs.create_job/2` returns, or `{:error, reason}` where
  reason is `{:invalid, field}`, `:repository_not_connected`,
  `:repository_config_unavailable`, `:invalid_repository_config`,
  `:unsupported_java`, `:no_macos_profile` or `:no_linux_profile`.
  """
  def create(%Project{} = project, attrs) when is_map(attrs) do
    project = Repo.preload(project, [:account, vcs_connection: :github_app_installation])

    with {:ok, request} <- validate(attrs),
         :ok <- source_unused(request.source_id),
         {:ok, repository, installation} <- repository(project),
         {:ok, setup} <- setup(project.account, repository, request.config, setup_kind(request)),
         :ok <- java_supported(setup[:java]),
         {:ok, profile} <- profile(project.account, setup, request) do
      APIJobs.create_job(project.account, %{
        profile: profile.name,
        repository: repository,
        repository_url: "#{String.trim_trailing(installation.client_url, "/")}/#{repository}.git",
        github_clone:
          if(!request.source_bundle,
            do: %{"installation_id" => installation.id, "repository" => repository_name(repository)}
          ),
        commit_sha: request.commit_sha,
        ref: request.ref,
        name: "#{request.action} #{request.scheme}",
        script: script(request, setup, repository),
        timeout_minutes: @timeout_minutes,
        idempotency_key: attrs[:idempotency_key],
        on_insert: fn job ->
          %RemoteBuild{}
          |> RemoteBuild.changeset(%{
            workflow_job_id: job.workflow_job_id,
            account_id: project.account.id,
            project_id: project.id,
            action: request.action,
            scheme: request.scheme,
            repository_id: repository_id(installation, repository),
            source_id: request.source_id,
            source_bundle: request.source_bundle,
            created_by_user_id: attrs[:created_by_user_id],
            created_by_token_id: attrs[:created_by_token_id],
            created_by_connection: attrs[:created_by_connection],
            receives_secrets: attrs[:receives_secrets] == true
          })
          |> Repo.insert!()

          # Counted from the build rather than the upload, which a build can
          # name long after reserving it.
          if request.source_id do
            {:ok, _job} =
              %{account_id: project.account.id, source_id: request.source_id}
              |> DeleteRemoteBuildSourceWorker.new(schedule_in: @build_source_retention_seconds)
              |> Oban.insert()
          end
        end
      })
    end
  end

  @doc "What to tell whoever queued a build that `create/2` refused, through the API or MCP."
  def error_message(:repository_not_connected), do: "Connect the project to its GitHub repository to build it remotely."

  def error_message(:no_macos_profile),
    do:
      "No macOS runner profile matches the Xcode and macOS the repository's tuist.toml pins. Create one, or change the pin."

  def error_message(:no_linux_profile),
    do:
      "The account has no Linux runner profile on Tuist's image, or none named as the repository's [remote.linux] table asks. Create one, or change the table."

  def error_message(:unsupported_java) do
    versions = @jdks |> Map.keys() |> Enum.sort_by(&String.to_integer/1) |> Enum.join(", ")
    "Remote builds can't install the java version the repository's [remote.linux] table asks for. Use one of #{versions}."
  end

  def error_message(:invalid_repository_config),
    do: "The [sandbox] or [remote] tables of the repository's tuist.toml are invalid."

  def error_message(:repository_config_unavailable),
    do: "The repository's tuist.toml could not be read from GitHub. Try again."

  def error_message(:allowance_exhausted), do: "The account's runner allowance is exhausted."
  def error_message(:unknown_profile), do: "No runner profile matches the profile field."
  def error_message({:invalid, field}), do: "The #{field} field is invalid."

  @doc """
  Reserves the objects a remote build's source is uploaded to:
  `{:ok, %{source_id: id, upload_url: url, bundle_upload_url: url}}`. The
  first takes the working-tree patch, the second a Git bundle of the commit;
  each takes one `PUT` for ten minutes.
  """
  # The reservation's own deletion skips a patch a build applies: that build
  # deletes it when it completes or its own retention passes.
  def create_source(%Account{} = account) do
    source_id = Ecto.UUID.generate()

    {:ok, _job} =
      %{account_id: account.id, source_id: source_id, unless_used: true}
      |> DeleteRemoteBuildSourceWorker.new(schedule_in: @source_retention_seconds)
      |> Oban.insert()

    {:ok,
     %{
       source_id: source_id,
       upload_url:
         Storage.generate_upload_url(source_key(account.id, source_id), account, expires_in: @source_upload_seconds),
       bundle_upload_url:
         Storage.generate_upload_url(bundle_key(account.id, source_id), account, expires_in: @source_upload_seconds)
     }}
  end

  @doc "Whether a remote build applies the patch."
  def source_used?(source_id) do
    Repo.exists?(from(r in RemoteBuild, where: r.source_id == ^source_id))
  end

  # One build per patch: the first to complete deletes it.
  defp source_unused(nil), do: :ok
  defp source_unused(source_id), do: if(source_used?(source_id), do: {:error, {:invalid, "source_id"}}, else: :ok)

  @doc "The object key of an uploaded patch."
  def source_key(account_id, source_id), do: source_prefix(account_id) <> "#{source_id}.patch"

  @doc "The object key of an uploaded commit bundle."
  def bundle_key(account_id, source_id), do: source_prefix(account_id) <> "#{source_id}.bundle"

  @doc "The prefix of all of an account's uploaded sources."
  def source_prefix(account_id), do: "runner-remote-builds/#{account_id}/"

  @doc "Deletes the patch of a completed job, when it is a remote build that uploaded one."
  def job_completed(workflow_job_id) do
    from(r in RemoteBuild,
      where: r.workflow_job_id == ^workflow_job_id and not is_nil(r.source_id),
      select: %{account_id: r.account_id, source_id: r.source_id}
    )
    |> Repo.all()
    |> delete_sources()
  end

  @doc """
  Deletes the patches of a project's remote builds. Call it before deleting
  the project, whose deletion cascades the rows that name them.
  """
  def delete_project_sources(project_id) do
    from(r in RemoteBuild,
      where: r.project_id == ^project_id and not is_nil(r.source_id),
      select: %{account_id: r.account_id, source_id: r.source_id}
    )
    |> Repo.all()
    |> delete_sources()
  end

  defp delete_sources(sources) do
    sources |> Enum.map(&DeleteRemoteBuildSourceWorker.new/1) |> Oban.insert_all()
    :ok
  end

  @doc "The remote build of the account's job, or nil."
  def get(account_id, workflow_job_id) do
    Repo.one(from(r in RemoteBuild, where: r.account_id == ^account_id and r.workflow_job_id == ^workflow_job_id))
  end

  @doc """
  Whether `subject` may read the account's job and its logs, as far as remote
  builds and checks go: any other job is left to the runners read policy. A
  remote build runs a working tree's uncommitted changes, so even a public
  account's remote builds are its members' only, as their Previews are, and an
  account token limited to some projects follows only their builds. Its checks'
  logs are its members' only too, and such a token's repositories'
  (`Tuist.Checks.job_permitted?/3`).
  """
  def job_readable?(subject, %{id: _} = account, workflow_job_id) do
    remote_build = get(account.id, workflow_job_id)

    cond do
      remote_build != nil ->
        Authorization.authorize(:runners_remote_build_read, subject, account) == :ok and
          project_permitted?(subject, remote_build)

      Checks.runner_job?(workflow_job_id) ->
        Checks.job_permitted?(subject, account, workflow_job_id)

      true ->
        true
    end
  end

  @doc """
  Whether `subject` may cancel the account's remote build `workflow_job_id`
  as whoever may start it: the account's `:remote_build_write` and the
  project's `:remote_build`, which limits a token to its projects and to
  issuers who still administer the account. False for any other job.
  """
  def cancelable?(subject, %{id: _} = account, workflow_job_id) do
    case get(account.id, workflow_job_id) do
      nil ->
        false

      remote_build ->
        %{project: project} = Repo.preload(remote_build, project: :account)

        Authorization.authorize(:runners_remote_build_write, subject, account) == :ok and
          Authorization.authorize(:project_remote_build, subject, project) == :ok
    end
  end

  defp project_permitted?(%AuthenticatedAccount{} = subject, remote_build),
    do: AuthorizationChecks.project_access_permitted(subject, Repo.preload(remote_build, :project).project)

  defp project_permitted?(_subject, _remote_build), do: true

  @secrets_withheld "This build didn't receive the project's secrets. Only builds started by someone signed in who can manage the account's secrets do."

  @doc """
  Adds to a claimed job's payload what a remote build needs besides the
  clone token: an account token that only writes the project's Previews,
  the URLs the patch and the commit's bundle (`source_url`, which the runner
  checks out) download from, the secrets of the vaults connected to its project, and the server's
  URL and the project's handle for the `tuist` commands. A token minted for
  an earlier claim of the same job is deleted. Any other job's payload is
  returned unchanged.
  """
  def put_acquisition(payload, %{workflow_job_id: workflow_job_id, account_id: account_id} = job) do
    case Repo.one(
           from(r in RemoteBuild,
             where: r.workflow_job_id == ^workflow_job_id and r.account_id == ^account_id,
             preload: [:account, project: :account]
           )
         ) do
      nil ->
        {:ok, payload}

      remote_build ->
        with {:ok, payload} <- acquisition(payload, remote_build),
             # Last, so the log only has builds that got this far.
             {:ok, values, withheld?} <- Secrets.deliver(remote_build, job) do
          payload = if withheld?, do: put_in(payload, ["env", "TUIST_SECRETS_NOTICE"], @secrets_withheld), else: payload
          # Tuist's own win over a secret of the same name, which `Secrets`
          # refuses anyway.
          {:ok, Map.update!(payload, "secrets", &Map.merge(values, &1))}
        end
    end
  end

  defp acquisition(payload, %RemoteBuild{project: project, account: account} = remote_build) do
    expires_at =
      DateTime.add(
        DateTime.utc_now(),
        div(payload["timeout_seconds"] || @timeout_minutes * 60, 60) + @token_grace_minutes,
        :minute
      )

    case Accounts.create_account_token(%{
           account: account,
           creator_kind: "remote_build",
           # Reads Tuist's module and compilation caches, never writes them, as
           # with CI's cache volumes.
           scopes: [
             "project:previews:write",
             "project:builds:write",
             "project:runs:write",
             "project:tests:write",
             "project:cache:read",
             "account:cache:read"
           ],
           name: "rb-#{remote_build.workflow_job_id}-#{Base.encode16(:crypto.strong_rand_bytes(3), case: :lower)}",
           expires_at: DateTime.truncate(expires_at, :second),
           project_ids: [project.id]
         }) do
      {:ok, {token, value}} ->
        previous = remote_build.token_id
        {:ok, _} = remote_build |> Ecto.Changeset.change(token_id: token.id) |> Repo.update()
        if previous, do: Repo.delete_all(from(t in Accounts.AccountToken, where: t.id == ^previous))

        secrets = Map.put(payload["secrets"] || %{}, "TUIST_TOKEN", value)

        {payload, secrets} =
          put_source_urls(payload, secrets, remote_build, payload["timeout_seconds"] || @timeout_minutes * 60)

        env =
          Map.merge(payload["env"] || %{}, %{
            "TUIST_URL" => Environment.app_url(),
            "TUIST_REMOTE_BUILD_PROJECT" => "#{project.account.name}/#{project.name}"
          })

        {:ok, Map.merge(payload, %{"secrets" => secrets, "env" => env})}

      _ ->
        {:error, :remote_build_token_unavailable}
    end
  end

  # The patch's URL reaches the script as a secret; the bundle's, the job
  # runner, which fetches it in place of cloning.
  defp put_source_urls(payload, secrets, %RemoteBuild{source_id: nil}, _expires_in), do: {payload, secrets}

  defp put_source_urls(payload, secrets, %RemoteBuild{account: account} = remote_build, expires_in) do
    url = &Storage.generate_download_url(&1, account, expires_in: expires_in)
    secrets = Map.put(secrets, "TUIST_REMOTE_BUILD_SOURCE_URL", url.(source_key(account.id, remote_build.source_id)))

    if remote_build.source_bundle,
      do: {Map.put(payload, "source_url", url.(bundle_key(account.id, remote_build.source_id))), secrets},
      else: {payload, secrets}
  end

  @doc """
  The remote build a Preview upload belongs to, when the account token the
  job received uploads it, or nil. Its Preview is private and sends no
  notification.
  """
  def preview_upload(%AuthenticatedAccount{token_id: token_id}) when is_binary(token_id) do
    Repo.one(from(r in RemoteBuild, where: r.token_id == ^token_id))
  end

  def preview_upload(_subject), do: nil

  @doc """
  The Preview a remote build's upload goes to: `{:ok, {preview, :reused | :remote_build}}`.
  A remote build shares one Preview, private whatever the project's default
  visibility, since it is built from uncommitted work. Each platform's upload
  of the same build joins it, but never a shared Preview the build adopted.
  """
  # The lock makes uploads running at once share one Preview. Creating it and
  # recording it commit together, because readers tell it from a shared one by
  # its record.
  def find_or_create_preview(%RemoteBuild{workflow_job_id: workflow_job_id}, attrs) do
    Repo.transaction(fn ->
      remote_build = Repo.one!(from(r in RemoteBuild, where: r.workflow_job_id == ^workflow_job_id, lock: "FOR UPDATE"))
      current = remote_build.preview_id && Repo.get(Preview, remote_build.preview_id)

      if current && AppBuilds.remote_build_preview?(current) do
        {current, :reused}
      else
        {:ok, preview} = AppBuilds.create_preview(Map.merge(attrs, %{track: attrs.track || "", visibility: :private}))
        {:ok, _remote_build} = put_preview(remote_build, preview.id)
        {preview, :remote_build}
      end
    end)
  end

  @doc """
  Points a remote build at the project's Preview that already holds its app,
  when its upload repeats an existing app build (the same binary ID and build
  version, as a rebuild of unchanged source makes), and deletes the empty
  Preview the upload created for it.
  """
  def adopt_existing_preview(%RemoteBuild{} = remote_build, %Preview{} = created, binary_id, build_version)
      when is_binary(binary_id) and is_binary(build_version) do
    existing =
      Repo.one(
        from(b in AppBuild,
          join: p in assoc(b, :preview),
          where:
            b.binary_id == ^binary_id and b.build_version == ^build_version and p.project_id == ^created.project_id and
              p.id != ^created.id,
          select: p.id,
          limit: 1
        )
      )

    if existing do
      # Together: `created` without its record would read as a shared preview.
      {:ok, _created} =
        Repo.transaction(fn ->
          {:ok, _remote_build} = put_preview(remote_build, existing)
          Repo.delete!(created)
        end)
    end

    :ok
  end

  def adopt_existing_preview(_remote_build, _created, _binary_id, _build_version), do: :ok

  # Forced, since the caller's struct can be older than the record.
  defp put_preview(%RemoteBuild{} = remote_build, preview_id) do
    remote_build |> Ecto.Changeset.change() |> Ecto.Changeset.force_change(:preview_id, preview_id) |> Repo.update()
  end

  defp validate(%{action: "gradle"} = attrs) do
    with {:ok, arguments} <- gradle_arguments(attrs),
         {:ok, directory} <- directory(attrs),
         {:ok, source_id} <- source_id(attrs),
         {:ok, source_bundle} <- source_bundle(attrs, source_id),
         {:ok, config} <- config(attrs) do
      {:ok,
       %{
         action: "gradle",
         arguments: arguments,
         # What the job's name and the record show, within their 255 characters.
         scheme: arguments |> Enum.join(" ") |> String.slice(0, 200),
         directory: directory,
         cli_version: if(is_binary(attrs[:cli_version]) and attrs[:cli_version] =~ @cli_version, do: attrs[:cli_version]),
         source_id: source_id,
         source_bundle: source_bundle,
         config: config,
         preview: attrs[:preview] != false,
         commit_sha: attrs[:commit_sha],
         ref: attrs[:ref] || ""
       }}
    end
  end

  defp validate(attrs) do
    with {:ok, action} <- one_of(attrs, :action, @actions),
         {:ok, scheme} <- value(attrs, :scheme, required: true),
         {:ok, configuration} <- value(attrs, :configuration, default: @default_configuration),
         {:ok, destination} <- value(attrs, :destination),
         {:ok, container} <- container(attrs),
         {:ok, only_testing} <- only_testing(attrs, action),
         {:ok, source_id} <- source_id(attrs),
         {:ok, source_bundle} <- source_bundle(attrs, source_id),
         {:ok, config} <- config(attrs) do
      {:ok,
       %{
         action: action,
         scheme: scheme,
         configuration: configuration,
         destination: destination,
         container: container,
         only_testing: only_testing,
         source_id: source_id,
         source_bundle: source_bundle,
         config: config,
         preview: action == "build" and attrs[:preview] != false,
         commit_sha: attrs[:commit_sha],
         ref: attrs[:ref] || ""
       }}
    end
  end

  defp source_id(attrs) do
    case attrs[:source_id] do
      nil ->
        {:ok, nil}

      id ->
        case Ecto.UUID.cast(id) do
          {:ok, id} -> {:ok, id}
          :error -> {:error, {:invalid, "source_id"}}
        end
    end
  end

  # A bundle is uploaded with the patch, under its source ID.
  defp source_bundle(attrs, source_id) do
    case attrs[:source_bundle] do
      nil -> {:ok, false}
      false -> {:ok, false}
      true when is_binary(source_id) -> {:ok, true}
      _ -> {:error, {:invalid, "source_bundle"}}
    end
  end

  defp config(attrs) do
    case attrs[:config] do
      nil -> {:ok, nil}
      config when is_binary(config) and byte_size(config) <= @max_config_bytes -> {:ok, config}
      _ -> {:error, {:invalid, "config"}}
    end
  end

  defp one_of(attrs, field, values) do
    if attrs[field] in values, do: {:ok, attrs[field]}, else: {:error, {:invalid, Atom.to_string(field)}}
  end

  defp value(attrs, field, opts \\ []) do
    case attrs[field] do
      nil -> if opts[:required], do: {:error, {:invalid, Atom.to_string(field)}}, else: {:ok, opts[:default]}
      value -> if valid_value?(value), do: {:ok, value}, else: {:error, {:invalid, Atom.to_string(field)}}
    end
  end

  defp valid_value?(value) do
    is_binary(value) and value != "" and byte_size(value) <= @max_value_bytes and String.valid?(value) and
      not String.match?(value, ~r/[\x00-\x1f\x7f]/)
  end

  defp container(attrs) do
    case {attrs[:workspace], attrs[:project_path]} do
      {nil, nil} -> {:ok, nil}
      {workspace, nil} -> relative_path(workspace, ".xcworkspace", "workspace", "-workspace")
      {nil, project} -> relative_path(project, ".xcodeproj", "project_path", "-project")
      _both -> {:error, {:invalid, "workspace"}}
    end
  end

  # A path inside the checkout: relative, without `..`, naming the bundle
  # xcodebuild expects for the flag.
  defp relative_path(path, extension, field, flag) do
    if valid_value?(path) and String.ends_with?(path, extension) and not String.starts_with?(path, "/") and
         ".." not in Path.split(path) do
      {:ok, {flag, path}}
    else
      {:error, {:invalid, field}}
    end
  end

  defp gradle_arguments(attrs) do
    case attrs[:arguments] do
      [_ | _] = arguments when length(arguments) <= @max_gradle_arguments ->
        if Enum.all?(arguments, &valid_value?/1), do: {:ok, arguments}, else: {:error, {:invalid, "arguments"}}

      _ ->
        {:error, {:invalid, "arguments"}}
    end
  end

  defp directory(attrs) do
    case attrs[:directory] do
      nil ->
        {:ok, "."}

      directory ->
        if valid_value?(directory) and not String.starts_with?(directory, "/") and ".." not in Path.split(directory),
          do: {:ok, directory},
          else: {:error, {:invalid, "directory"}}
    end
  end

  defp only_testing(attrs, action) do
    case attrs[:only_testing] do
      nil ->
        {:ok, []}

      identifiers when action == "test" and is_list(identifiers) and length(identifiers) <= @max_only_testing ->
        if Enum.all?(identifiers, &valid_value?/1),
          do: {:ok, identifiers},
          else: {:error, {:invalid, "only_testing"}}

      _ ->
        {:error, {:invalid, "only_testing"}}
    end
  end

  defp repository(%Project{vcs_connection: %{provider: :github} = connection}) do
    case connection do
      %{
        repository_full_handle: repository,
        github_app_installation: %GitHubAppInstallation{installation_id: id} = installation
      }
      when is_binary(repository) and is_binary(id) ->
        {:ok, repository, installation}

      _ ->
        {:error, :repository_not_connected}
    end
  end

  defp repository(_project), do: {:error, :repository_not_connected}

  # The repository's GitHub ID, which scopes the CI cache volumes the job
  # reads. Without it the job builds with empty caches.
  defp repository_id(installation, repository) do
    case GitHubClient.get_repository(installation, repository) do
      {:ok, %{"id" => id, "full_name" => full_name}} when is_integer(id) ->
        if String.downcase(full_name) == String.downcase(repository), do: id

      _ ->
        nil
    end
  end

  defp setup_kind(%{action: "gradle"}), do: :remote_linux
  defp setup_kind(_request), do: :remote

  defp setup(_account, _repository, config, kind) when is_binary(config) do
    case RepositorySetups.parse(config, kind) do
      {:ok, setup} -> {:ok, setup}
      {:error, _reason} -> {:error, :invalid_repository_config}
    end
  end

  defp setup(account, repository, nil, kind) do
    case RepositorySetups.config(account, repository, kind) do
      {:ok, setup} -> {:ok, setup}
      {:error, :invalid_repository_config} -> {:error, :invalid_repository_config}
      {:error, _reason} -> {:error, :repository_config_unavailable}
    end
  end

  defp java_supported(java) when is_nil(java) or is_map_key(@jdks, java), do: :ok
  defp java_supported(_java), do: {:error, :unsupported_java}

  # The profile `[remote.linux]` names, whatever image it runs, or else the
  # first by name on Tuist's image: an account image may lack the Android SDK.
  defp profile(account, setup, %{action: "gradle"}) do
    name = setup && setup[:profile]

    Profile
    |> where([p], p.account_id == ^account.id and p.platform == :linux)
    |> order_by([p], asc: p.name)
    |> Repo.all()
    |> Enum.find(&if(name, do: &1.name == name, else: is_nil(&1.account_image_id)))
    |> case do
      nil -> {:error, :no_linux_profile}
      profile -> {:ok, profile}
    end
  end

  defp profile(account, setup, _request) do
    xcode = setup && setup[:xcode]
    os = setup && setup[:os]

    Profile
    |> where([p], p.account_id == ^account.id and p.platform == :macos)
    |> order_by([p], asc: p.name)
    |> Repo.all()
    |> Enum.find(&((is_nil(xcode) or &1.xcode_version == xcode) and (is_nil(os) or profile_os(&1) == os)))
    |> case do
      nil -> {:error, :no_macos_profile}
      profile -> {:ok, profile}
    end
  end

  # macOS profiles written before they could pick a release run on Tahoe.
  defp profile_os(%Profile{os_version: nil}), do: "macos-26"
  defp profile_os(%Profile{os_version: os}), do: os

  defp repository_name(repository), do: repository |> String.split("/") |> List.last()

  # The prepare script installs the checkout's mise tools in its own process;
  # the shims make them, `tuist` among them, available to the commands after it.
  # The image's preinstalled Tuist comes last, for repositories that pin none,
  # as for sandbox commands: CI jobs' PATH leaves it out.
  @mise_shims """
  if command -v mise >/dev/null 2>&1; then
    eval "$(mise activate bash --shims)"
  fi
  export PATH="$PATH:/opt/tuist/cli/bin"
  """

  # xcodebuild otherwise refuses to run a package's macros and build tool
  # plugins until someone trusts them in Xcode, which a runner has no one to
  # do. CI sets the same defaults (`.github/workflows/app.yml`).
  @skip_fingerprint_validation """
  defaults write com.apple.dt.Xcode IDESkipMacroFingerprintValidation -bool YES
  defaults write com.apple.dt.Xcode IDESkipPackagePluginFingerprintValidation -bool YES
  """

  # The Xcode cache proxy logs why the cache refused a credential (the
  # server's status and message) only to a file the VM takes with it, so a
  # build that lost its remote cache to a refusal shows those lines.
  @cache_refusals """
  trap 'grep -h "cache credential refused" "$HOME/.local/state/tuist/cas.log" >&2 2>/dev/null || true' EXIT
  """

  # Written when the build is queued, before anyone knows whether it gets the
  # project's secrets (`put_acquisition/2`).
  @secrets_notice """
  [ -z "${TUIST_SECRETS_NOTICE:-}" ] || echo "$TUIST_SECRETS_NOTICE" >&2
  """

  @doc false
  def script(%{action: "gradle"} = request, setup, repository), do: gradle_script(request, setup, repository)

  def script(request, setup, repository) do
    [
      @secrets_notice,
      checkout_at_ci_path(repository),
      @apply_source,
      attach_caches((setup && setup[:caches]) || []),
      @mise_shims,
      prepare(setup),
      @skip_fingerprint_validation,
      @cache_refusals,
      generate(request),
      """
      tuist_derived_data="$HOME/Library/Developer/Xcode/DerivedData/tuist-remote-build"
      """,
      if(request.action == "test" and is_nil(request.destination), do: @default_test_device),
      xcodebuild(request),
      if(request.preview, do: share(request))
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join()
  end

  # CI's checkout path on GitHub's macOS runners, so paths cached volumes and
  # the compilation cache recorded line up.
  defp checkout_at_ci_path(repository) do
    name = quote_arg(repository_name(repository))

    """
    tuist_checkout="$HOME/work/"#{name}/#{name}
    if [ "$PWD" != "$tuist_checkout" ]; then
      mkdir -p "$(dirname "$tuist_checkout")"
      rm -rf "$tuist_checkout"
      mv "$PWD" "$tuist_checkout"
      cd "$tuist_checkout"
    fi
    unset tuist_checkout
    """
  end

  defp attach_caches(caches) do
    Enum.join([@runner_caches, Enum.map_join(caches, &"(\n#{cache_volume(&1)}) &\n"), @export_runner_caches])
  end

  defp cache_volume(%{key: key, paths: paths, size: size}) do
    paths = Enum.map_join(paths, " ", &("--path " <> cache_path(&1)))
    size = if size, do: " --size " <> quote_arg(size), else: ""

    """
    if command -v tuist-cache-volume >/dev/null 2>&1; then
      tuist-cache-volume --key #{quote_arg(key)} #{paths}#{size} || echo "Warning: the #{key} cache could not be attached; building without it." >&2
    fi
    """
  end

  defp cache_path("~/" <> path), do: ~s("$HOME"/) <> quote_arg(path)
  defp cache_path(path), do: ~s("$PWD"/) <> quote_arg(path)

  defp prepare(%{prepare: path}) when is_binary(path), do: "./#{quote_arg(path)}\n"
  defp prepare(_setup), do: nil

  # A Tuist project generates in the directory of the workspace or project
  # the build names, which a monorepo keeps below the repository root. As in
  # CI, `tuist setup cache` starts the Xcode cache proxy before generating,
  # since the project's compilation cache reaches Tuist's remote cache only
  # through it.
  #
  # Like CI's `tuist generate App`, it focuses on the scheme's target, so the
  # project's other targets come from the module cache as binaries instead of
  # compiling from source. A scheme that names no target (the CLI says "The
  # following targets were not found") generates the whole project.
  #
  # A package `.build` restored from the cache volume CI's `tuist/install`
  # action keeps links its packages into the volume's `dependency-cache`, and
  # a plain `tuist install` can't read them, so it installs with the action's
  # flags then (`.github/actions/install`).
  defp generate(request) do
    directory =
      case request.container do
        {_flag, path} -> Path.dirname(path)
        nil -> "."
      end

    """
    tuist_install() {
      tuist_scratch="$(pwd -P)/.build"
      [ -f Tuist/Package.swift ] && tuist_scratch="$(pwd -P)/Tuist/.build"
      if [ -d "$tuist_scratch/dependency-cache" ]; then
        tuist install --force-resolved-versions --scratch-path "$tuist_scratch" --cache-path "$tuist_scratch/dependency-cache" --cached-directory-materialization=symlink
      else
        tuist install
      fi
    }
    tuist_generate() {
      tuist_generate_log=$(mktemp)
      if tuist generate #{quote_arg(request.scheme)} --no-open >"$tuist_generate_log" 2>&1; then
        cat "$tuist_generate_log"
      elif grep -q "targets were not found" "$tuist_generate_log"; then
        tuist generate --no-open
      else
        cat "$tuist_generate_log" >&2
        return 1
      fi
    }
    tuist_project_dir=#{quote_arg(directory)}
    if [ -f "$tuist_project_dir/Tuist.swift" ] || [ -f "$tuist_project_dir/Project.swift" ] || [ -f "$tuist_project_dir/Workspace.swift" ] || [ -f "$tuist_project_dir/Tuist/Config.swift" ]; then
      (cd "$tuist_project_dir" && { tuist setup cache || echo "Warning: the Xcode cache proxy could not start; building without the remote compilation cache." >&2; } && tuist_install && tuist_generate)
    fi
    unset tuist_project_dir
    """
  end

  defp xcodebuild(request) do
    container =
      case request.container do
        {flag, path} -> [flag, quote_arg(path)]
        nil -> []
      end

    destination =
      cond do
        request.destination -> quote_arg(request.destination)
        request.action == "test" -> ~s("id=$device")
        true -> quote_arg(@build_destination)
      end

    only_testing = Enum.map(request.only_testing, &quote_arg("-only-testing:" <> &1))

    Enum.join(
      ["tuist", "xcodebuild", request.action] ++
        container ++
        ["-scheme", quote_arg(request.scheme), "-configuration", quote_arg(request.configuration)] ++
        ["-destination", destination, "-derivedDataPath", ~s("$tuist_derived_data")] ++ only_testing,
      " "
    ) <> "\n"
  end

  # The app the scheme built, when it built one: an application bundle
  # (`CFBundlePackageType` APPL) among the simulator products, the scheme's
  # namesake first. Extensions and watch apps are inside it.
  defp share(request) do
    """
    tuist_app=""
    for tuist_candidate in "$tuist_derived_data"/Build/Products/*-iphonesimulator/*.app; do
      [ -f "$tuist_candidate/Info.plist" ] || continue
      [ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundlePackageType' "$tuist_candidate/Info.plist" 2>/dev/null)" = APPL ] || continue
      if [ "$(basename "$tuist_candidate" .app)" = #{quote_arg(request.scheme)} ]; then
        tuist_app="$tuist_candidate"
        break
      fi
      [ -n "$tuist_app" ] || tuist_app="$tuist_candidate"
    done
    if [ -n "$tuist_app" ]; then
      echo "Sharing $(basename "$tuist_app") as a Preview"
      # Shared from a directory whose tuist.toml names the project the build
      # was queued for, whatever handle the repository's own config names.
      # mise resolves tuist from the checkout's pins, so the binary is
      # resolved here, before leaving the checkout.
      tuist_bin=$(mise which tuist 2>/dev/null || command -v tuist)
      tuist_share_dir=$(mktemp -d)
      printf 'project = "%s"\\n' "$TUIST_REMOTE_BUILD_PROJECT" >"$tuist_share_dir/tuist.toml"
      # The server refuses an app whose binary ID and build version it already
      # has. A Debug app's binary ID is its stub executable's, which code
      # changes keep, so the build version carries the source fingerprint: a
      # rebuild of unchanged source keeps the earlier build's Preview, and any
      # change gets a new one. Set for this command only, so manifest caches
      # aren't keyed to it.
      if ! tuist_share_output=$(cd "$tuist_share_dir" && TUIST_PREVIEW_BUILD_VERSION_SUFFIX="$tuist_source_fingerprint" "$tuist_bin" share "$tuist_app" 2>&1); then
        case "$tuist_share_output" in
          *"already exists"*) echo "The app is unchanged since an earlier build, whose Preview it keeps." ;;
          *) echo "$tuist_share_output"; exit 1 ;;
        esac
      fi
      rm -rf "$tuist_share_dir"
    else
      echo "The scheme built no app, so there is no Preview."
    fi
    """
  end

  # Where CI's gradle-cache step keeps Gradle's user home, on the `tuist-gradle`
  # volume: its caches and wrapper distributions.
  @gradle_cache %{key: "tuist-gradle", paths: ["~/.gradle/caches", "~/.gradle/wrapper"], size: nil}

  @doc """
  The script of a Gradle build. Like an Apple build's, it checks out at CI's
  path and applies the patch, then attaches the `tuist-gradle` volume and the
  `[[remote.linux.caches]]` keys read-only, installs a JDK, runs the
  `prepare` script and, in `directory`, the Gradle wrapper with the request's
  arguments. Tuist's Gradle plugin, when the project applies it, reads the
  remote build cache with the job's token (whose stores Tuist refuses, which
  the plugin tolerates) and reports the build and its tests. When the build
  wrote one signed, non-test APK, the Tuist release that queued it shares the
  APK as a Preview, as an Apple build's app.
  """
  def gradle_script(request, setup, repository) do
    [
      @secrets_notice,
      checkout_at_ci_path(repository),
      @apply_source,
      Enum.map_join([@gradle_cache | (setup && setup[:caches]) || []], &cache_volume/1),
      jdk(setup && setup[:java]),
      prepare(setup),
      """
      cd #{quote_arg(request.directory)}
      if [ ! -f ./gradlew ]; then
        echo "There is no gradlew in $PWD. Remote builds run the project's Gradle wrapper." >&2
        exit 1
      fi
      [ -x ./gradlew ] || chmod +x ./gradlew
      tuist_gradle_started=$(mktemp)
      """,
      Enum.join(["./gradlew" | Enum.map(request.arguments, &quote_arg/1)], " ") <> "\n",
      if(request.preview, do: share_apk(request))
    ]
    |> Enum.reject(&(&1 in [nil, ""]))
    |> Enum.join()
  end

  # Without a pin, a JDK the image has is used. Otherwise the job downloads the
  # pinned release from GitHub and checks it before unpacking anything. It
  # never reuses a JDK already in the directory, which nothing has checked.
  defp jdk(java) do
    install? = if java, do: "true", else: "! command -v java >/dev/null 2>&1"
    java = java || @default_java
    {release, x64_sha256, aarch64_sha256} = Map.fetch!(@jdks, java)

    # jdk-21.0.13.1+2 -> 21.0.13.1_2, jdk8u514-b01 -> 8u514b01
    version = release |> String.replace(~r/\Ajdk-?/, "") |> String.replace("+", "_") |> String.replace("-b", "b")

    """
    if #{install?}; then
      case "$(uname -m)" in
        aarch64 | arm64) tuist_jdk_arch=aarch64 tuist_jdk_sha256=#{aarch64_sha256} ;;
        *) tuist_jdk_arch=x64 tuist_jdk_sha256=#{x64_sha256} ;;
      esac
      echo "Installing Temurin #{release}"
      tuist_jdk="$HOME/.cache/tuist-remote-build/jdk-#{java}"
      tuist_jdk_archive=$(mktemp)
      curl -fsSL --retry 3 -o "$tuist_jdk_archive" "https://github.com/adoptium/temurin#{java}-binaries/releases/download/#{URI.encode_www_form(release)}/OpenJDK#{java}U-jdk_${tuist_jdk_arch}_linux_hotspot_#{version}.tar.gz"
      if ! echo "$tuist_jdk_sha256  $tuist_jdk_archive" | sha256sum -c - >/dev/null; then
        echo "The downloaded JDK could not be verified against the checksum Tuist pins for #{release}, so it was not installed." >&2
        exit 1
      fi
      rm -rf "$tuist_jdk"
      mkdir -p "$tuist_jdk"
      tar -xzf "$tuist_jdk_archive" -C "$tuist_jdk" --strip-components=1
      rm -f "$tuist_jdk_archive"
      export JAVA_HOME="$tuist_jdk"
      export PATH="$JAVA_HOME/bin:$PATH"
      unset tuist_jdk tuist_jdk_arch tuist_jdk_archive tuist_jdk_sha256
    fi
    java -version 2>&1 | head -n 1
    """
  end

  # The APK the build wrote: Android Gradle Plugin outputs, without test and
  # unsigned ones, which a Preview cannot install. Several (flavors, ABI
  # splits) leave the choice to the developer. Tuist's Linux image has no
  # Tuist, so the release that queued the build is downloaded; a development
  # CLI sends no version, and its builds share nothing.
  defp share_apk(request) do
    """
    tuist_apks=$(find . -path '*/build/outputs/apk/*' -name '*.apk' -newer "$tuist_gradle_started" ! -path '*/androidTest/*' ! -name '*-unsigned.apk' 2>/dev/null | sort)
    tuist_apk_count=$(printf '%s' "$tuist_apks" | grep -c . || true)
    if [ "$tuist_apk_count" = 0 ]; then
      echo "The build wrote no APK, so there is no Preview."
    elif [ "$tuist_apk_count" != 1 ]; then
      echo "The build wrote $tuist_apk_count APKs, so there is no Preview. Build one variant, such as :app:assembleDebug, to share it:"
      printf '%s\\n' "$tuist_apks"
    else
      tuist_apk="$PWD/${tuist_apks#./}"
      tuist_bin=$(command -v tuist || true)
      tuist_version=#{if request.cli_version, do: quote_arg(request.cli_version), else: "''"}
      if [ -z "$tuist_bin" ] && [ -n "$tuist_version" ]; then
        tuist_bin="$HOME/.cache/tuist-remote-build/tuist-$tuist_version/tuist"
        if [ ! -x "$tuist_bin" ]; then
          mkdir -p "$(dirname "$tuist_bin")"
          curl -fsSL --retry 3 "https://github.com/tuist/tuist/releases/download/$tuist_version/tuist-linux-$(uname -m).tar.gz" | tar -xz -C "$(dirname "$tuist_bin")"
        fi
      fi
      if [ -z "$tuist_bin" ]; then
        echo "This Tuist CLI is not a release, so there is no Preview."
      else
        echo "Sharing $(basename "$tuist_apk") as a Preview"
        tuist_share_dir=$(mktemp -d)
        printf 'project = "%s"\\n' "$TUIST_REMOTE_BUILD_PROJECT" >"$tuist_share_dir/tuist.toml"
        if ! tuist_share_output=$(cd "$tuist_share_dir" && "$tuist_bin" share "$tuist_apk" 2>&1); then
          case "$tuist_share_output" in
            *"already exists"*) echo "The app is unchanged since an earlier build, whose Preview it keeps." ;;
            *) echo "$tuist_share_output"; exit 1 ;;
          esac
        fi
        rm -rf "$tuist_share_dir"
      fi
    fi
    """
  end

  defp quote_arg(value), do: "'" <> String.replace(value, "'", ~S('\'')) <> "'"
end
