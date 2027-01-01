defmodule Tuist.Checks do
  @moduledoc """
  CI, and any other verification of a change, written in Struo: the
  `trigger(...)` declarations of the root `struo.star` are a repository's
  checks, and Tuist runs them on the account's runners.

  Runs belong to the account: any repository its GitHub App installation covers
  can have checks, with or without a Tuist project connected to it.

  A run (`Checks.Run`) is one repository event. It goes through:

  1. `planning`: a runner job asks Struo which triggers the event starts and
     posts the plan back (`receive_plan/2`).
  2. `running`: each `invoke` entry of those triggers is a job
     (`Checks.Job`) on its own runner.
  3. `passed`, `failed`, `cancelled`, or `skipped` when nothing started.

  Runner jobs are API jobs (`Tuist.Runners.APIJobs`), so their queueing,
  billing, logs and cancellation are the runners' own. Everything that can
  move a run (a plan, a finished job, a cancellation) commits its fact and an
  `AdvanceRunWorker` in one transaction, and `advance/1` derives the next step
  from the stored state under the run's row lock, so any replica can take it
  and a retry repeats nothing.

  A pull request's triggers are read from its base commit, so it can't drop
  its own checks; other events read them from the commit they test. Jobs run
  code anyone who can push wrote, so only those of a `trusted` run receive the
  secrets of the vaults connected to the repository (`Tuist.Secrets`) and can
  write the cache. Planning jobs never receive any. Pull requests from forks don't
  start runs.
  """

  import Ecto.Query

  alias Ecto.Changeset
  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.AccountToken
  alias Tuist.Accounts.Audit
  alias Tuist.Accounts.AuthenticatedAccount
  alias Tuist.Accounts.User
  alias Tuist.Authorization
  alias Tuist.Checks.Job
  alias Tuist.Checks.Run
  alias Tuist.Checks.Struo
  alias Tuist.Checks.Targets
  alias Tuist.Checks.Workers.AdvanceRunWorker
  alias Tuist.Checks.Workers.GitHubCheckWorker
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.GitHub.App
  alias Tuist.GitHub.Client
  alias Tuist.Projects.VCSConnection
  alias Tuist.Repo
  alias Tuist.Runners.Analytics
  alias Tuist.Runners.APIJobs
  alias Tuist.Runners.Profile
  alias Tuist.Runners.WorkflowJob
  alias Tuist.Sandboxes.RepositorySetups
  alias Tuist.Secrets
  alias Tuist.Telemetry
  alias Tuist.VCS
  alias Tuist.VCS.GitHubAppInstallation

  @plan_token_salt "checks_plan"
  # A day in the runner queue plus the planning job's timeout, with room.
  @plan_token_max_age 26 * 60 * 60
  @plan_timeout_minutes 10
  @job_timeout_minutes 60
  @token_grace_minutes 30
  # GitHub's compare lists at most this many files.
  @max_compared_files 300
  # A run that has only just changed is still being told.
  @stale_minutes 10
  @page_size 20
  @rerun_key "rerun:"
  @secrets_withheld "This job didn't receive the repository's secrets. Only workflows started by a push to the default branch do."

  @doc "Whether the account can use checks at all."
  def available?(account), do: Environment.runners_available?() and FeatureFlags.ci_enabled?(account)

  @doc """
  Whether `subject` may read the private runs and logs of all the account's
  repositories. Public account access alone covers only runs of public
  repositories and never their logs, and an account token limited to some
  projects covers only its repositories (`private_repositories/2`).
  """
  def logs_readable?(%AuthenticatedAccount{all_projects: false}, _account), do: false
  def logs_readable?(subject, account), do: Authorization.authorize(:runners_check_logs_read, subject, account) == :ok

  @doc """
  The repositories whose private runs, and what their jobs print, `subject`
  may read or act on: `:all`, or the lowercase names of the GitHub
  repositories connected to the projects of an account token limited to some
  projects. Runs belong to repositories, not projects, so such a token
  otherwise reaches every repository of the account. Pass it as
  `private_repositories:` to every way to read runs.
  """
  def private_repositories(%AuthenticatedAccount{all_projects: false, project_ids: project_ids} = subject, account) do
    if Authorization.authorize(:runners_check_logs_read, subject, account) == :ok do
      Repo.all(
        from(c in VCSConnection,
          join: p in assoc(c, :project),
          where: p.account_id == ^account.id and p.id in ^project_ids and c.provider == :github,
          distinct: true,
          select: fragment("lower(?)", c.repository_full_handle)
        )
      )
    else
      []
    end
  end

  def private_repositories(subject, account), do: if(logs_readable?(subject, account), do: :all, else: [])

  @doc "Whether `private_repositories/2`'s answer covers `repository`."
  def repository_permitted?(:all, _repository), do: true

  def repository_permitted?(repositories, repository) when is_binary(repository),
    do: String.downcase(repository) in repositories

  def repository_permitted?(_repositories, _repository), do: false

  @doc """
  Whether `subject` may read what the account's check job `workflow_job_id`
  prints, or act on it: whether its run's repository is one
  `private_repositories/2` covers.
  """
  def job_permitted?(subject, account, workflow_job_id) do
    case private_repositories(subject, account) do
      :all ->
        true

      repositories ->
        Repo.exists?(
          from(r in Run,
            left_join: j in assoc(r, :jobs),
            where: r.account_id == ^account.id and fragment("lower(?)", r.repository) in ^repositories,
            where: r.plan_workflow_job_id == ^workflow_job_id or j.workflow_job_id == ^workflow_job_id
          )
        )
    end
  end

  @doc "Whether a runner job plans or runs checks."
  def runner_job?(workflow_job_id) do
    Repo.exists?(from(j in Job, where: j.workflow_job_id == ^workflow_job_id)) or
      Repo.exists?(from(r in Run, where: r.plan_workflow_job_id == ^workflow_job_id))
  end

  @doc """
  The check run whose plan or job the runner job is, as `%{trusted: _,
  created_by_user_id: _}`, or nil. A run GitHub started has no user.
  """
  def job_run(workflow_job_id) do
    Repo.one(
      from(j in Job,
        join: r in assoc(j, :run),
        where: j.workflow_job_id == ^workflow_job_id,
        select: map(r, [:trusted, :created_by_user_id]),
        limit: 1
      )
    ) ||
      Repo.one(
        from(r in Run,
          where: r.plan_workflow_job_id == ^workflow_job_id,
          select: map(r, [:trusted, :created_by_user_id]),
          limit: 1
        )
      )
  end

  @doc "Whether the runner job runs checks that can receive the account's secrets."
  def trusted_job?(workflow_job_id) do
    Repo.exists?(from(j in Job, join: r in assoc(j, :run), where: j.workflow_job_id == ^workflow_job_id and r.trusted))
  end

  @doc """
  Whether the runner job plans a trusted run. It holds no secret, but whoever
  controls it chooses what the run's jobs do with theirs, so reaching into it
  takes the same permission.
  """
  def plans_trusted_run?(workflow_job_id) do
    Repo.exists?(from(r in Run, where: r.plan_workflow_job_id == ^workflow_job_id and r.trusted))
  end

  @doc """
  Seconds a checks worker waits after a failed attempt. Its ten attempts take
  over an hour, which outlasts an exhausted GitHub rate limit.
  """
  def retry_delay(attempt), do: min(15 * 2 ** (attempt - 1), 900)

  @doc """
  The PubSub topic with `{:check_run_updated, run_id}` for each change of the
  account's runs, and `{:check_targets_updated, %{run_id: _, job_id: _}}` while
  a job's targets progress or print something.
  """
  def topic(account_id), do: "checks:#{account_id}"

  @doc "Tells open pages that a job's targets changed."
  def broadcast_targets(%{run_id: run_id, job_id: job_id, account_id: account_id}),
    do: Tuist.PubSub.broadcast(%{run_id: run_id, job_id: job_id}, topic(account_id), :check_targets_updated)

  @doc """
  Starts a run for an event of one of the account's repositories.

  `attrs` takes `repository` (its `owner/name`), `event` (a Struo event name), `ref`, `revision`,
  `definition_revision`, `idempotency_key`, and optionally `base`,
  `pull_request_number`, `trusted`, `created_by_user_id` and
  `github_repository_id`, GitHub's ID the repository must have. The same key
  returns the first run. A newer run of a pull request cancels its older ones.

  Returns `{:ok, run}` or `{:error, reason}`, where reason is
  `:checks_unavailable`, `:github_not_connected`, `:unknown_repository`,
  `:github_unavailable`, which
  is worth another try, or a changeset. What goes
  wrong later, a missing runner profile included, is the run's `error`: a run
  a webhook started has nobody else to tell.
  """
  def start_run(%Account{} = account, attrs) do
    with :ok <- check_available(account),
         {:ok, installation} <- installation(account.id),
         %{valid?: true} = changeset <- Run.create_changeset(Map.put(attrs, :account_id, account.id)) do
      run = Changeset.apply_changes(changeset)

      case Repo.get_by(Run,
             account_id: account.id,
             repository: run.repository,
             idempotency_key: run.idempotency_key
           ) do
        # The attempt that created it may have stopped before this.
        %Run{} = run ->
          supersede(run)
          {:ok, run}

        # Both read GitHub, so before the transaction.
        nil ->
          {id, clone, public?} = read_repository(installation, run.repository)
          changeset = Changeset.change(changeset, github_repository_id: id, public_repository: public?)
          setup = setup(account, run.repository, :linux)
          expected = attrs[:github_repository_id]

          cond do
            {:error, :github_unavailable} in [clone, setup] -> {:error, :github_unavailable}
            # Another repository has taken over the name.
            expected && id && id != expected -> {:error, :unknown_repository}
            true -> insert_run(changeset, account, installation, clone, setup, attrs[:rerun])
          end
      end
    else
      %Changeset{} = changeset -> {:error, changeset}
      {:error, _reason} = error -> error
    end
  end

  @doc """
  Whether a webhook's pull request still has the commit and base branch it was
  sent for. Webhooks can arrive late and out of order. True for other events.
  """
  def current_pull_request?(_account, %{"pull_request_number" => nil}), do: {:ok, true}

  def current_pull_request?(account, %{"pull_request_number" => number} = args) do
    with {:ok, installation} <- installation(account.id),
         {:ok, %{"head" => %{"sha" => revision}, "base" => %{"ref" => branch}}} <-
           Client.get_pull_request(%{
             repository_full_handle: args["repository"],
             installation: installation,
             pr_number: number
           }) do
      {:ok, revision == args["revision"] and "refs/heads/#{branch}" == args["ref"]}
    end
  end

  def current_pull_request?(_account, _args), do: {:ok, true}

  @doc """
  Starts a run somebody asked for in `repository`: `ref` (the default branch
  by default) at `revision` (its head by default), as a `manual` or `schedule`
  event. A repository `private_repositories:` leaves out is unknown.
  """
  def start_requested_run(%Account{} = account, attrs, opts \\ []) do
    with :ok <- check_available(account),
         {:ok, installation} <- installation(account.id),
         {:ok, repository, default_branch} <- github_repository(installation, attrs[:repository]),
         true <-
           repository_permitted?(Keyword.get(opts, :private_repositories, :all), repository) ||
             {:error, :unknown_repository},
         ref = attrs[:ref] || "refs/heads/#{default_branch}",
         {:ok, revision} <- revision(attrs[:revision], ref, repository, installation) do
      start_run(account, %{
        repository: repository,
        event: attrs[:event] || "manual",
        ref: ref,
        revision: revision,
        definition_revision: revision,
        idempotency_key: "requested:" <> (attrs[:idempotency_key] || UUIDv7.generate()),
        created_by_user_id: attrs[:created_by_user_id]
      })
    end
  end

  @doc "Starts a new run of the same event at the same commits."
  def rerun(%Run{} = run, subject) when is_struct(subject, User) or is_struct(subject, AuthenticatedAccount) do
    run = Repo.preload(run, :account)

    # Vaults are resolved at acquisition, so even a run with no vault today
    # could receive secrets by the time its jobs start.
    if run.trusted and Authorization.authorize(:secrets_update, subject, run.account) != :ok do
      {:error, :secrets_access_required}
    else
      {user_id, token_id} =
        case subject do
          %User{id: id} -> {id, nil}
          %AuthenticatedAccount{issued_by: user, token_id: id} -> {user && user.id, id}
        end

      attrs =
        Map.take(run, [
          :repository,
          :github_repository_id,
          :event,
          :ref,
          :revision,
          :base,
          :definition_revision,
          :pull_request_number,
          :trusted
        ])

      start_run(
        run.account,
        Map.merge(attrs, %{
          idempotency_key: @rerun_key <> UUIDv7.generate(),
          created_by_user_id: user_id,
          created_by_token_id: token_id,
          rerun: {run.id, subject}
        })
      )
    end
  end

  @doc "What to tell whoever asked for a run `start_run/2` or `start_requested_run/2` refused."
  def error_message(:secrets_access_required), do: "Rerunning a trusted workflow run requires account:secrets:write."
  def error_message(:checks_unavailable), do: "Workflows are not available for this account."
  def error_message(:github_not_connected), do: "Install Tuist's GitHub App for this account to run workflows."
  def error_message(:github_unavailable), do: "The repository could not be read from GitHub. Try again in a moment."
  def error_message(:unknown_repository), do: "The repository could not be read from GitHub."

  def error_message(:unknown_ref),
    do: "The branch could not be read from GitHub. Pass a branch that exists, or a revision."

  def error_message(%Changeset{errors: errors}),
    do: Enum.map_join(errors, "; ", fn {field, {message, _opts}} -> "#{field} #{message}" end)

  def error_message(_reason), do: "The run could not be started. Try again."

  defp check_available(account) do
    if available?(account), do: :ok, else: {:error, :checks_unavailable}
  end

  defp installation(account_id) do
    case VCS.get_github_app_installation_for_account(account_id) do
      {:ok, %GitHubAppInstallation{installation_id: id} = installation} when is_binary(id) -> {:ok, installation}
      _ -> {:error, :github_not_connected}
    end
  end

  # GitHub's own spelling of the name, which webhooks use too. The installation
  # has to cover it, since its token can read any public repository.
  defp github_repository(installation, repository) do
    with true <- is_binary(repository) and repository =~ Run.repository_format(),
         {:ok, %{full_name: _}} <- VCS.installation_repository(installation, repository),
         {:ok, %{"full_name" => name, "default_branch" => branch}} <- Client.get_repository(installation, repository) do
      {:ok, name, branch}
    else
      {:error, :github_unavailable} -> {:error, :github_unavailable}
      _ -> {:error, :unknown_repository}
    end
  end

  defp revision(revision, _ref, _repository, _installation) when is_binary(revision), do: {:ok, revision}

  defp revision(nil, "refs/heads/" <> branch, repository, installation) do
    case Client.get_branch(installation, repository, branch) do
      {:ok, %{"commit" => %{"sha" => sha}}} -> {:ok, sha}
      _ -> {:error, :unknown_ref}
    end
  end

  defp revision(nil, _ref, _repository, _installation), do: {:error, :unknown_ref}

  @doc """
  The repository with this `owner/name` that can have checks, as
  `{:ok, %{id: _, full_name: _}}`: one that the account's GitHub App
  installation covers.
  """
  def repository(%Account{} = account, name) do
    with :ok <- check_available(account),
         {:ok, installation} <- installation(account.id),
         do: VCS.installation_repository(installation, to_string(name))
  end

  @doc "The names of the repositories `repository/2` finds, or none when GitHub can't list them."
  def installed_repositories(%Account{} = account) do
    with {:ok, installation} <- installation(account.id),
         {:ok, repositories} <- VCS.get_github_app_installation_repositories(installation) do
      repositories |> Enum.map(& &1.full_name) |> Enum.sort_by(&String.downcase/1)
    else
      _ -> []
    end
  end

  defp clone(installation, repository), do: installation |> read_repository(repository) |> elem(1)

  # GitHub's ID of the repository, and what a runner job clones with: nothing for a public one, whose
  # installation may not grant Tuist its contents. Checking that a private one
  # does here turns a job that could never be claimed into an error.
  defp read_repository(installation, repository) do
    name = repository |> String.split("/") |> List.last()

    case Client.get_repository(installation, repository) do
      {:ok, %{"private" => false} = found} ->
        {found["id"], {:ok, nil}, Map.get(found, "visibility", "public") == "public"}

      {:ok, found} ->
        case App.create_scoped_installation_token(installation, [name], %{"contents" => "read"}) do
          {:ok, _token} -> {found["id"], {:ok, %{"installation_id" => installation.id, "repository" => name}}, false}
          {:error, reason} -> {found["id"], unreadable(reason), false}
        end

      {:error, reason} ->
        {nil, unreadable(reason), false}
    end
  end

  defp unreadable(reason), do: {:error, if(refused?(reason), do: :repository_unreadable, else: :github_unavailable)}

  # GitHub's client describes errors in words. An answer of GitHub's that isn't
  # a rate limit or an outage would be the same the next time.
  defp refused?("Unexpected status code: 4" <> _), do: true
  defp refused?("GitHub App is not configured"), do: true
  defp refused?("SSRF guard rejected" <> _), do: true
  # What a token gets when the installation may not read the repository.
  defp refused?("Failed to get installation token"), do: true
  defp refused?(_reason), do: false

  defp insert_run(changeset, account, installation, clone, setup, rerun) do
    fn ->
      run = Repo.insert!(changeset, on_conflict: :nothing, conflict_target: [:account_id, :repository, :idempotency_key])

      # A concurrent delivery of the same event won: its row has another ID.
      case Repo.get(Run, run.id) do
        nil ->
          {:existing, Repo.get_by!(Run, Map.to_list(Map.take(run, [:account_id, :repository, :idempotency_key])))}

        run ->
          if rerun do
            {original_id, subject} = rerun
            Audit.record!(account.id, "rerun", "check_run", run.id, subject, %{original_run_id: original_id})
          end

          {:created, queue_planning(run, account, installation, clone, setup)}
      end
    end
    |> Repo.transaction()
    |> case do
      {:ok, {:existing, run}} ->
        supersede(run)
        {:ok, run}

      {:ok, {:created, run}} ->
        supersede(run)
        broadcast(run)
        {:ok, run}

      {:error, _reason} = error ->
        error
    end
  end

  defp queue_planning(run, account, installation, clone, setup) do
    if run.event == "vcs.change_proposed", do: enqueue_check(run)

    token = Phoenix.Token.sign(Tuist.Web.endpoint(), @plan_token_salt, run.id)

    event =
      %{event: run.event, ref: run.ref, revision: run.revision, base: run.base}
      |> Map.reject(fn {_key, value} -> is_nil(value) end)
      |> JSON.encode!()

    with {:ok, clone} <- clone,
         {:ok, setup} <- setup,
         {:ok, profile} <- profile(account, :linux, setup),
         {:ok, job, _outcome} <-
           APIJobs.create_job(
             account,
             Map.merge(job_attrs(run, installation, clone), %{
               name: "Plan workflows",
               idempotency_key: "checks-plan:#{run.id}",
               profile: profile,
               commit_sha: run.definition_revision,
               ref: if(run.event == "vcs.change_proposed", do: run.ref, else: checkout_ref(run)),
               script: Struo.plan_script(),
               env: %{"TUIST_URL" => Environment.app_url(), "TUIST_CHECKS_EVENT" => event},
               secrets: %{"TUIST_CHECKS_TOKEN" => token},
               timeout_minutes: @plan_timeout_minutes
             })
           ) do
      run |> Changeset.change(plan_workflow_job_id: job.workflow_job_id) |> Repo.update!()
    else
      {:error, reason} -> finish(run, "failed", job_error_message(reason))
    end
  end

  # Only a trusted run names the default branch, which lets its job move the
  # repository's cached checkout (`CacheVolumes.Identity.resolve_checkout/1`).
  defp job_attrs(run, installation, clone) do
    %{
      repository: run.repository,
      repository_url: repository_url(run, installation) <> ".git",
      github_clone: clone,
      default_branch: if(run.trusted, do: default_branch(run))
    }
  end

  # Git allows names the runners don't. Those only lose the cached checkout.
  defp default_branch(%Run{ref: "refs/heads/" <> branch}), do: if(APIJobs.Job.branch?(branch), do: branch)

  defp repository_url(run, installation), do: "#{String.trim_trailing(installation.client_url, "/")}/#{run.repository}"

  @doc "The page of the run's pull request on GitHub, or nil."
  def pull_request_url(%Run{pull_request_number: nil}), do: nil

  def pull_request_url(%Run{} = run) do
    case installation(run.account_id) do
      {:ok, installation} -> "#{repository_url(run, installation)}/pull/#{run.pull_request_number}"
      _ -> nil
    end
  end

  # The ref a host that refuses to serve a bare commit is asked for instead.
  defp checkout_ref(%Run{event: "vcs.change_proposed", pull_request_number: number}), do: "refs/pull/#{number}/head"
  defp checkout_ref(run), do: run.ref

  defp setup(account, repository, platform) do
    kind = if platform == :linux, do: :checks_linux, else: :checks_macos

    case RepositorySetups.config(account, repository, kind) do
      {:ok, setup} -> {:ok, setup || %{prepare: nil, profile: nil}}
      {:error, :invalid_repository_config} -> {:error, :invalid_repository_config}
      {:error, _reason} -> {:error, :github_unavailable}
    end
  end

  # The profile the table names, or else the first by name on Tuist's image.
  defp profile(account, platform, setup) do
    from(p in Profile, where: p.account_id == ^account.id and p.platform == ^platform, order_by: [asc: p.name])
    |> Repo.all()
    |> Enum.find(&if(setup.profile, do: &1.name == setup.profile, else: is_nil(&1.account_image_id)))
    |> case do
      nil -> {:error, {:no_profile, platform}}
      profile -> {:ok, profile.name}
    end
  end

  defp job_error_message(:allowance_exhausted), do: "The account's runner allowance is exhausted."
  defp job_error_message(:unknown_profile), do: "The account's runner profile can't take jobs right now."
  defp job_error_message(:repository_unreadable), do: "Tuist's GitHub App can't read this repository's contents."

  defp job_error_message(:invalid_repository_config),
    do: "The [workflows] tables of the repository's tuist.toml are invalid."

  defp job_error_message(:no_machine), do: "Tuist has no runner for this operating system and architecture."
  defp job_error_message({:no_profile, :linux}), do: "The account has no matching Linux runner profile."
  defp job_error_message({:no_profile, :macos}), do: "The account has no matching macOS runner profile."
  defp job_error_message(_reason), do: "The runner job could not be created."

  defp supersede(%Run{pull_request_number: nil}), do: :ok

  defp supersede(run) do
    rerun? = String.starts_with?(run.idempotency_key, @rerun_key)

    # A newer event's run can be inserted first.
    newer =
      from(r in Run,
        where: r.account_id == ^run.account_id and r.repository == ^run.repository,
        where: r.pull_request_number == ^run.pull_request_number and r.id > ^run.id,
        where: not like(r.idempotency_key, ^"#{@rerun_key}%")
      )

    if not rerun? and Repo.exists?(newer), do: cancel_run(run)

    query =
      from(r in Run,
        where: r.account_id == ^run.account_id and r.repository == ^run.repository,
        where: r.pull_request_number == ^run.pull_request_number,
        where: r.status in ^Run.unfinished_statuses() and r.id < ^run.id
      )

    # Rerunning an older commit must not cancel the newest commit's run.
    query =
      if rerun?,
        do: where(query, [r], r.revision == ^run.revision),
        else: query

    query
    |> Repo.all()
    |> Enum.each(&cancel_run/1)
  end

  @doc "Stores the plan the holder of a planning job's `token` posts."
  def receive_plan(token, plan) when is_map(plan) do
    with {:ok, run_id} <-
           Phoenix.Token.verify(Tuist.Web.endpoint(), @plan_token_salt, token, max_age: @plan_token_max_age) do
      update_locked(run_id, fn
        %Run{status: "planning", plan: nil} = run ->
          run = run |> Changeset.change(plan: Struo.trim_plan(plan)) |> Repo.update!()
          enqueue_advance(run.id)
          run

        run ->
          run
      end)
    end
  end

  @doc "Cancels an unfinished run and its jobs. Pass the requesting `:actor` or the system's `:error`."
  def cancel_run(%Run{id: id}, opts \\ []) do
    update_locked(id, fn run ->
      if Run.finished?(run) do
        run
      else
        if actor = opts[:actor], do: Audit.record!(run.account_id, "cancelled", "check_run", id, actor)
        enqueue_advance(run.id)
        finish(run, "cancelled", opts[:error])
      end
    end)
  end

  @doc "Records that a runner started one of a run's jobs."
  def job_started(workflow_job_id) do
    from(j in Job, where: j.workflow_job_id == ^workflow_job_id and j.status == "queued", select: j.run_id)
    |> Repo.update_all(set: [status: "running", started_at: now()])
    |> broadcast_updated()
  end

  @doc """
  Records a completed runner job, when it is a run's. The runners call it in
  the transaction that completes the job, so the run always learns of it.
  """
  def job_completed(workflow_job_id, conclusion) do
    case Repo.get_by(Job, workflow_job_id: workflow_job_id) do
      %Job{} = job ->
        if not Job.finished?(job) do
          job |> Changeset.change(status: job_status(conclusion), finished_at: now()) |> Repo.update!()
          delete_token(job.token_id)
        end

        enqueue_advance(job.run_id)

      nil ->
        run_id = Repo.one(from(r in Run, where: r.plan_workflow_job_id == ^workflow_job_id, select: r.id))
        if run_id, do: enqueue_advance(run_id)
    end

    :ok
  end

  defp job_status("success"), do: "passed"
  defp job_status("cancelled"), do: "cancelled"
  defp job_status(_conclusion), do: "failed"

  @doc """
  Takes the run's next step, if its stored state has one. Returns `:ok`, or
  `{:error, :github_unavailable}` when the step needs another try.
  """
  def advance(run_id) do
    case Repo.get(Run, run_id) do
      %Run{status: "planning", plan: nil} = run -> check_planning(run)
      %Run{status: "planning"} = run -> start_jobs(run)
      %Run{status: "running"} = run -> settle(run)
      %Run{status: "cancelled"} = run -> cancel_jobs(run)
      _ -> :ok
    end
  end

  @doc """
  Catches up the runs whose jobs ended without them being told, as when a
  replica from before checks completed a job during a deploy, and those whose
  next step was lost. Without it a pull request would wait for its check
  forever. Returns how many it found.
  """
  def settle_stale_runs do
    before = DateTime.add(DateTime.utc_now(), -@stale_minutes, :minute)
    completed = from(w in WorkflowJob, where: w.completed_at < ^before)

    untold =
      Repo.all(
        from(j in Job,
          join: r in assoc(j, :run),
          join: w in subquery(completed),
          on: w.workflow_job_id == j.workflow_job_id,
          where: r.status in ^Run.unfinished_statuses() and j.status in ^Job.unfinished_statuses(),
          select: {j.workflow_job_id, w.conclusion}
        )
      )

    stopped =
      Repo.all(
        from(r in Run,
          as: :run,
          left_join: w in subquery(completed),
          on: w.workflow_job_id == r.plan_workflow_job_id,
          where: r.updated_at < ^before,
          # A step that waits for its next try isn't lost.
          where:
            not exists(
              from(o in Oban.Job,
                where: o.queue == "checks" and o.state in ["available", "scheduled", "executing", "retryable"],
                where: o.worker == ^inspect(AdvanceRunWorker),
                where: fragment("?->>'run_id' = ?::text", o.args, parent_as(:run).id)
              )
            ),
          where:
            (r.status == "planning" and (not is_nil(r.plan) or not is_nil(w.workflow_job_id))) or
              (r.status == "running" and
                 not exists(
                   from(j in Job, where: j.run_id == parent_as(:run).id and j.status in ^Job.unfinished_statuses())
                 )),
          select: r.id
        )
      )

    Enum.each(untold, fn {workflow_job_id, conclusion} ->
      {:ok, :ok} = Repo.transaction(fn -> job_completed(workflow_job_id, conclusion) end)
    end)

    Enum.each(stopped, &enqueue_advance/1)
    length(untold) + length(stopped)
  end

  @doc """
  Fails a run whose jobs can't be started. Another worker may have started them
  meanwhile, and then the run goes on.
  """
  def fail_run(run_id, message) do
    update_locked(run_id, fn
      %Run{status: "planning"} = run -> finish(run, "failed", message)
      run -> run
    end)
  end

  # Reached when the planning job completed. A plan it posted is stored by
  # then, since the job posts it before it exits.
  defp check_planning(%Run{} = run) do
    update_locked(run.id, fn
      %Run{status: "planning", plan: nil} = run ->
        finish(run, "failed", "The planning job finished without a plan. Its log says why.")

      run ->
        run
    end)

    :ok
  end

  defp start_jobs(run) do
    %{account: account} = Repo.preload(run, :account)

    case if(available?(account), do: Struo.jobs(run.plan), else: {:error, error_message(:checks_unavailable)}) do
      {:error, message} ->
        fail_run(run.id, message)
        :ok

      {:ok, []} ->
        update_locked(run.id, &if(Run.finished?(&1), do: &1, else: finish(&1, "skipped", nil)))
        :ok

      {:ok, jobs} ->
        case installation(account.id) do
          {:ok, installation} ->
            queue_jobs(run, jobs, account, installation)

          {:error, reason} ->
            fail_run(run.id, error_message(reason))
            :ok
        end
    end
  end

  defp queue_jobs(%Run{repository: repository} = run, jobs, account, installation) do
    platforms = jobs |> Enum.map(&Struo.platform(&1.configuration)) |> Enum.uniq() |> Enum.reject(&is_nil/1)

    # Read before the transaction: they call GitHub.
    context = %{
      account: account,
      installation: installation,
      clone: clone(installation, repository),
      changed_files: if(Enum.any?(jobs, &is_nil(&1.target)), do: changed_files(run, repository, installation)),
      setups: Map.new(platforms, &{&1, setup(account, repository, &1)})
    }

    if {:error, :github_unavailable} in [context.clone | Map.values(context.setups)] do
      {:error, :github_unavailable}
    else
      update_locked(run.id, &insert_jobs(&1, jobs, context))
      :ok
    end
  end

  # GitHub's compare starts at the merge base, as a pull request's diff does.
  # Without a base, or with more files than GitHub lists, every test runs.
  defp changed_files(%Run{base: nil}, _repository, _installation), do: nil

  defp changed_files(run, repository, installation) do
    case Client.compare_commits(%{
           repository_full_handle: repository,
           installation: installation,
           base: run.base,
           head: run.revision
         }) do
      {:ok, %{"files" => files}} when is_list(files) and length(files) < @max_compared_files ->
        files
        |> Enum.flat_map(&[&1["filename"], &1["previous_filename"]])
        |> Enum.reject(&is_nil/1)
        |> Enum.uniq()

      _ ->
        nil
    end
  end

  defp insert_jobs(%Run{status: "planning"} = run, jobs, context) do
    run = run |> Changeset.change(status: "running") |> Repo.update!()

    jobs
    |> Enum.with_index()
    |> Enum.each(fn {attrs, position} ->
      job = Repo.insert!(struct!(Job, Map.merge(attrs, %{run_id: run.id, position: position})))

      changes =
        case queue_job(run, job, context) do
          {:ok, api_job} -> %{workflow_job_id: api_job.workflow_job_id}
          {:error, reason} -> %{status: "failed", error: job_error_message(reason), finished_at: now()}
        end

      job |> Changeset.change(changes) |> Repo.update!()
    end)

    enqueue_check(run)
    # Settles a run none of whose jobs could be queued.
    enqueue_advance(run.id)
    run
  end

  defp insert_jobs(run, _jobs, _context), do: run

  defp queue_job(run, job, %{account: account} = context) do
    with {:ok, platform} <- machine(job),
         {:ok, clone} <- context.clone,
         {:ok, setup} <- context.setups[platform],
         {:ok, profile} <- profile(account, platform, setup),
         {:ok, api_job, _outcome} <-
           APIJobs.create_job(
             account,
             Map.merge(job_attrs(run, context.installation, clone), %{
               name: String.slice("#{job.trigger} / #{Job.name(job)}", 0, 255),
               idempotency_key: "checks-job:#{job.id}",
               profile: profile,
               commit_sha: run.revision,
               ref: checkout_ref(run),
               script: Struo.job_script(platform, job, setup.prepare, context.changed_files),
               timeout_minutes: @job_timeout_minutes
             })
           ) do
      {:ok, api_job}
    end
  end

  defp machine(job) do
    case Struo.platform(job.configuration) do
      nil -> {:error, :no_machine}
      platform -> {:ok, platform}
    end
  end

  defp settle(run) do
    update_locked(run.id, fn
      %Run{status: "running"} = run ->
        statuses = Repo.all(from(j in Job, where: j.run_id == ^run.id, select: j.status))

        cond do
          Enum.any?(statuses, &(&1 in Job.unfinished_statuses())) -> report_progress(run, statuses)
          "failed" in statuses -> finish(run, "failed", nil)
          "cancelled" in statuses -> finish(run, "cancelled", nil)
          true -> finish(run, "passed", nil)
        end

      run ->
        run
    end)

    :ok
  end

  # The check's title counts the finished jobs.
  defp report_progress(run, statuses) do
    if Enum.any?(statuses, &(&1 not in Job.unfinished_statuses())), do: enqueue_check(run)
    run
  end

  defp cancel_jobs(run) do
    from(j in Job,
      where: j.run_id == ^run.id and j.status in ^Job.unfinished_statuses() and not is_nil(j.workflow_job_id),
      select: j.workflow_job_id
    )
    |> Repo.all()
    |> Enum.concat(List.wrap(run.plan_workflow_job_id))
    |> Enum.each(&APIJobs.cancel_job(run.account_id, &1))

    # Also reached as each of its jobs stops, which an open page follows.
    broadcast(run)
    :ok
  end

  # Call it in a transaction that holds the run.
  defp finish(run, status, error) do
    run = run |> Changeset.change(status: status, error: error, finished_at: now()) |> Repo.update!()
    if check?(run), do: enqueue_check(run)
    :telemetry.execute(Telemetry.event_name_check_run_finished(), %{count: 1}, %{status: status, event: run.event})
    run
  end

  # A pull request always gets a check, which a repository can require. An
  # event that starts nothing elsewhere leaves none.
  defp check?(run), do: run.event == "vcs.change_proposed" or run.status != "skipped"

  defp update_locked(run_id, fun) do
    fn ->
      case Repo.one(from(r in Run, where: r.id == ^run_id, lock: "FOR UPDATE")) do
        nil -> Repo.rollback(:not_found)
        run -> fun.(run)
      end
    end
    |> Repo.transaction()
    |> tap(fn
      {:ok, run} -> broadcast(run)
      _error -> :ok
    end)
  end

  defp enqueue_advance(run_id), do: %{run_id: run_id} |> AdvanceRunWorker.new() |> Oban.insert!()
  defp enqueue_check(run), do: %{run_id: run.id} |> GitHubCheckWorker.new() |> Oban.insert!()

  defp broadcast(run), do: Tuist.PubSub.broadcast(run.id, topic(run.account_id), :check_run_updated)

  defp broadcast_updated({_count, run_ids}) do
    from(r in Run, where: r.id in ^run_ids) |> Repo.all() |> Enum.each(&broadcast/1)
  end

  @doc """
  Gives a claimed check job the secrets of the vaults connected to its
  repository, when its run is trusted, and the token Struo reaches the cache and
  reports with. The token covers the account's projects connected to the run's repository; a
  repository without one gets no token. Any other job's payload is returned
  unchanged. The token ends with the job, and one minted for an earlier claim
  is deleted.

  An account that lost access since gets its run cancelled instead.
  """
  def put_acquisition(payload, %{workflow_job_id: workflow_job_id} = runner_job) do
    case Repo.one(from(j in Job, where: j.workflow_job_id == ^workflow_job_id, preload: [run: :account])) do
      nil ->
        {:ok, payload}

      %{run: run} = job ->
        with {:ok, payload} <- acquisition(payload, job),
             # Last, so the log only has jobs that got this far.
             {:ok, values, withheld?} <- Secrets.deliver(run, runner_job) do
          payload = if withheld?, do: put_in(payload, ["env", "TUIST_SECRETS_NOTICE"], @secrets_withheld), else: payload
          {:ok, Map.put(payload, "secrets", Map.merge(values, payload["secrets"] || %{}))}
        end
    end
  end

  defp acquisition(payload, %{run: run} = job) do
    case available?(run.account) && project_ids(run) do
      false ->
        cancel_run(run, error: error_message(:checks_unavailable))
        {:error, :checks_unavailable}

      [] ->
        {:ok, put_env(payload, %{})}

      project_ids ->
        mint_token(payload, job, project_ids)
    end
  end

  defp project_ids(run) do
    Repo.all(
      from(c in VCSConnection,
        join: p in assoc(c, :project),
        where: p.account_id == ^run.account_id and c.provider == :github,
        where: fragment("lower(?)", c.repository_full_handle) == ^String.downcase(run.repository),
        select: p.id
      )
    )
  end

  defp put_env(payload, env) do
    env = (payload["env"] || %{}) |> Map.merge(env) |> Map.put("TUIST_URL", Environment.app_url())
    Map.put(payload, "env", env)
  end

  defp mint_token(payload, %Job{run: %Run{account: account} = run} = job, project_ids) do
    # Never account:cache:write: the account's repositories share that cache, and
    # one that anybody can merge to could change what another's jobs read there.
    writes = if run.trusted, do: ["project:cache:write"], else: []
    # Struo would otherwise try writes the token refuses.
    read_only = if run.trusted, do: %{}, else: %{"STRUO_CACHE_READ_ONLY" => "true"}

    case Accounts.create_account_token(%{
           account: account,
           scopes:
             ["project:builds:write", "project:runs:write", "project:tests:write"] ++
               ["project:cache:read", "account:cache:read"] ++ writes,
           name: "checks-#{job.workflow_job_id}-#{Base.encode16(:crypto.strong_rand_bytes(3), case: :lower)}",
           expires_at:
             DateTime.utc_now()
             |> DateTime.add(@job_timeout_minutes + @token_grace_minutes, :minute)
             |> DateTime.truncate(:second),
           project_ids: project_ids
         }) do
      {:ok, {token, value}} ->
        job |> Changeset.change(token_id: token.id) |> Repo.update!()
        delete_token(job.token_id)
        Targets.delete(job.id)

        {:ok,
         payload
         |> put_env(read_only)
         |> Map.put("secrets", Map.put(payload["secrets"] || %{}, "TUIST_TOKEN", value))}

      _ ->
        {:error, :checks_token_unavailable}
    end
  end

  defp delete_token(nil), do: :ok
  defp delete_token(token_id), do: Repo.delete_all(from(t in AccountToken, where: t.id == ^token_id))

  @doc "An account's run with its jobs, or `{:error, :not_found}`."
  def get_run(%Account{id: account_id}, id, opts \\ []) do
    with {:ok, id} <- UUIDv7.cast(id),
         %Run{} = run <- Repo.get(visible_runs(account_id, opts), id) do
      {:ok, Repo.preload(run, created_by_user: :account, jobs: from(j in Job, order_by: j.position))}
    else
      _ -> {:error, :not_found}
    end
  end

  @doc """
  A page of an account's runs with their jobs, newest first, as
  `{runs, next_cursor}`. `opts` takes `repository`, `status`, `page_size` (up to 100) and
  `after`, the cursor of the previous page. Pushes that started no trigger
  are left out, since every push to every branch is planned.
  """
  def list_runs(%Account{id: account_id}, opts \\ []) do
    page_size = opts |> Keyword.get(:page_size) |> Kernel.||(@page_size) |> min(100)
    query = account_id |> runs_query(opts) |> order_by([r], desc: r.id) |> limit(^(page_size + 1))

    query =
      case UUIDv7.cast(opts[:after]) do
        {:ok, cursor} -> where(query, [r], r.id < ^cursor)
        :error -> query
      end

    {runs, rest} = query |> Repo.all() |> Enum.split(page_size)
    {runs, if(rest != [], do: List.last(runs).id)}
  end

  @doc """
  Page `page:` of the runs the dashboard's table lists, as
  `{runs, has_next_page?}`. It leaves out what `list_runs/2` does.

  `repository:`, `status:` and `event:` take `{:== | :!=, value}`. `search:`
  keeps runs whose pull request number, pushed branch or tag, or repository
  contains the text, or whose commit starts with it. `sort_by:` is `:started`,
  `:repository` or `:duration`, which puts unfinished runs last.
  """
  def list_runs_page(%Account{id: account_id}, opts \\ []) do
    offset = (Keyword.get(opts, :page, 1) - 1) * @page_size
    order = runs_order(Keyword.get(opts, :sort_by, :started), Keyword.get(opts, :sort_order, :desc))

    {runs, rest} =
      account_id
      |> runs_query(opts)
      |> order_by(^order)
      |> limit(^(@page_size + 1))
      |> offset(^offset)
      |> Repo.all()
      |> Enum.split(@page_size)

    {runs, rest != []}
  end

  # Run ids are UUIDv7, so they sort by time.
  defp runs_order(:started, order), do: [{order, :id}]
  defp runs_order(:repository, order), do: [{order, dynamic([r], fragment("lower(?)", r.repository))}, {:desc, :id}]

  defp runs_order(:duration, order) do
    nulls_last = if order == :asc, do: :asc_nulls_last, else: :desc_nulls_last
    [{nulls_last, dynamic([r], fragment("? - ?", r.finished_at, r.inserted_at))}, {:desc, :id}]
  end

  # Runs of public repositories and the private ones `private_repositories:`
  # names (`private_repositories/2`); all of them without it.
  defp visible_runs(account_id, opts) do
    query = from(r in Run, where: r.account_id == ^account_id)

    case Keyword.get(opts, :private_repositories, :all) do
      :all -> query
      [] -> where(query, [r], r.public_repository)
      names -> where(query, [r], r.public_repository or fragment("lower(?)", r.repository) in ^names)
    end
  end

  defp runs_query(account_id, opts) do
    query =
      from(r in visible_runs(account_id, opts),
        where: not (r.status == "skipped" and r.event == "vcs.ref_changed"),
        preload: [jobs: ^from(j in Job, order_by: j.position)]
      )

    Enum.reduce(opts, query, fn
      {_key, nil}, query -> query
      {:repository, name}, query -> where(query, [r], fragment("lower(?)", r.repository) == ^String.downcase(name))
      {field, {:!=, value}}, query when field in [:status, :event] -> where(query, [r], field(r, ^field) != ^value)
      {field, {:==, value}}, query when field in [:status, :event] -> where(query, [r], field(r, ^field) == ^value)
      {:status, status}, query -> where(query, [r], r.status == ^status)
      {:search, search}, query -> search_runs(query, String.trim(search))
      _option, query -> query
    end)
  end

  defp search_runs(query, ""), do: query

  defp search_runs(query, search) do
    term = String.replace(search, ["\\", "%", "_"], &("\\" <> &1))
    number = "%#{String.trim_leading(term, "#")}%"
    revision = String.downcase(term) <> "%"
    contains = "%#{term}%"

    # A pull request's `ref` is the branch it would merge into, which the
    # table doesn't show, so it doesn't match.
    where(
      query,
      [r],
      like(r.revision, ^revision) or ilike(r.repository, ^contains) or
        like(fragment("?::text", r.pull_request_number), ^number) or
        (is_nil(r.pull_request_number) and
           ilike(fragment("regexp_replace(?, '^refs/(heads|tags)/', '')", r.ref), ^contains))
    )
  end

  @doc """
  What the dashboard charts of the runs started in `period`, a `{start, end}`
  of DateTimes, optionally of one `repository`: how many there were, how many
  failed and how long those that passed or failed took, in milliseconds. Each
  has its trend against the equally long period before and a value per bucket.
  """
  def runs_analytics(%Account{id: account_id}, {start_at, end_at}, opts \\ []) do
    query = account_id |> runs_query(Keyword.take(opts, [:repository, :private_repositories])) |> exclude(:preload)
    current = where(query, [r], r.inserted_at >= ^start_at and r.inserted_at <= ^end_at)
    previous_start = DateTime.add(start_at, -DateTime.diff(end_at, start_at))
    previous = where(query, [r], r.inserted_at >= ^previous_start and r.inserted_at < ^start_at)

    bucket = Analytics.bucket_for_window(start_at, end_at)
    dates = start_at |> Analytics.bucket_range(end_at, bucket) |> Enum.to_list()
    by_date = runs_metrics_by_bucket(current, bucket)
    values = fn metric -> Enum.map(dates, &(by_date |> Map.get(&1, %{}) |> Map.get(metric, 0))) end

    current = current |> select_runs_metrics() |> Repo.one() |> runs_metrics()
    previous = previous |> select_runs_metrics() |> Repo.one() |> runs_metrics()
    count = &%{count: current[&1], trend: trend(previous[&1], current[&1]), dates: dates, values: values.(&1)}

    duration = %{
      dates: dates,
      avg: current.avg,
      p50: current.p50,
      p90: current.p90,
      p99: current.p99,
      trend_avg: trend(previous.avg, current.avg),
      trend_p50: trend(previous.p50, current.p50),
      trend_p90: trend(previous.p90, current.p90),
      trend_p99: trend(previous.p99, current.p99),
      avg_values: values.(:avg),
      p50_values: values.(:p50),
      p90_values: values.(:p90),
      p99_values: values.(:p99)
    }

    %{bucket: bucket, runs: count.(:runs), failed: count.(:failed), duration: duration}
  end

  defp runs_metrics_by_bucket(query, bucket) do
    query
    |> select_runs_metrics()
    |> select_merge([r], %{
      date: selected_as(fragment("date_trunc(?, ?, 'UTC')", ^Atom.to_string(bucket), r.inserted_at), :date)
    })
    |> group_by(selected_as(:date))
    |> Repo.all()
    |> Map.new(fn %{date: date} = row ->
      {if(bucket == :day, do: DateTime.to_date(date), else: DateTime.truncate(date, :second)), runs_metrics(row)}
    end)
  end

  # Cancelled and skipped runs would pull the duration down.
  defp select_runs_metrics(query) do
    from(r in query,
      select: %{
        runs: count(r.id),
        failed: filter(count(r.id), r.status == "failed"),
        avg:
          fragment(
            "(avg(extract(epoch from (? - ?)) * 1000) filter (where ? in ('passed', 'failed')))::float8",
            r.finished_at,
            r.inserted_at,
            r.status
          ),
        percentiles:
          fragment(
            "percentile_cont('{0.5,0.9,0.99}'::float8[]) within group (order by (extract(epoch from (? - ?)) * 1000)::float8) filter (where ? in ('passed', 'failed'))",
            r.finished_at,
            r.inserted_at,
            r.status
          )
      }
    )
  end

  defp runs_metrics(row) do
    [p50, p90, p99] = row.percentiles || [0, 0, 0]
    %{runs: row.runs, failed: row.failed, avg: trunc(row.avg || 0), p50: trunc(p50), p90: trunc(p90), p99: trunc(p99)}
  end

  # Neutral when either period has nothing, as on the runner pages.
  defp trend(previous, current) when previous == 0 or current == 0, do: 0.0
  defp trend(previous, current), do: Float.round((current / previous - 1) * 100, 1)

  @doc """
  The repositories to offer for a run: those with runs, and those the
  account's projects are connected to.
  """
  def repositories(%Account{id: account_id}, opts \\ []) do
    connected =
      from(c in VCSConnection,
        join: p in assoc(c, :project),
        where: p.account_id == ^account_id and c.provider == :github,
        distinct: true,
        select: c.repository_full_handle
      )

    from(r in visible_runs(account_id, opts), distinct: true, select: r.repository)
    |> Repo.all()
    |> Enum.concat(if(Keyword.get(opts, :private_repositories, :all) == :all, do: Repo.all(connected), else: []))
    |> Enum.uniq_by(&String.downcase/1)
    |> Enum.sort_by(&String.downcase/1)
  end

  @doc "The run as the REST API and MCP return it."
  def serialize_run(%Run{} = run, %Account{} = account) do
    %{
      id: run.id,
      url: Environment.app_url(path: "/#{account.name}/workflows/run/#{run.id}"),
      repository: run.repository,
      status: run.status,
      error: run.error,
      event: run.event,
      ref: run.ref,
      revision: run.revision,
      base: run.base,
      definition_revision: run.definition_revision,
      pull_request_number: run.pull_request_number,
      plan_workflow_job_id: run.plan_workflow_job_id,
      inserted_at: DateTime.to_iso8601(run.inserted_at),
      finished_at: run.finished_at && DateTime.to_iso8601(run.finished_at),
      jobs:
        Enum.map(run.jobs, fn job ->
          %{
            id: job.id,
            trigger: job.trigger,
            name: Job.name(job),
            verb: job.verb,
            target: job.target,
            os: job.configuration["os"],
            arch: job.configuration["arch"],
            status: job.status,
            error: job.error,
            workflow_job_id: job.workflow_job_id,
            started_at: job.started_at && DateTime.to_iso8601(job.started_at),
            finished_at: job.finished_at && DateTime.to_iso8601(job.finished_at)
          }
        end)
    }
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
