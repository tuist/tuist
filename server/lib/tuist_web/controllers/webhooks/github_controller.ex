defmodule TuistWeb.Webhooks.GitHubController do
  use TuistWeb, :controller

  alias Tuist.Bundles
  alias Tuist.Checks.Workers.StartRunWorker
  alias Tuist.Environment
  alias Tuist.Projects
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.Runners.Dispatch
  alias Tuist.Runners.Workers.DispatchWorker
  alias Tuist.Runners.Workers.RecordWorkflowRunWorker
  alias Tuist.Runners.WorkflowRuns
  alias Tuist.Snapshots
  alias Tuist.Tests.Coverage.Gates
  alias Tuist.Tests.Coverage.Gates.Workers.CheckRunWorker
  alias Tuist.VCS
  alias Tuist.VCS.GitHubAppInstallation

  require Logger

  @doc """
  Resolves the HMAC signing secret for an inbound GitHub webhook and,
  when a per-installation row owns the request, stashes it on
  `conn.assigns[:github_installation]` so post-HMAC handlers don't
  redo a potentially-ambiguous lookup.

  Two ways an installation gets a webhook secret:

    * **Per-installation** — manifest-flow registrations (GHES) persist
      `webhook_secret` directly on the `GitHubAppInstallation` row,
      Cloak-encrypted. Each customer's GHES App has its own secret.

    * **Global env var** — github.com installations leave
      `webhook_secret` `nil` and rely on
      `TUIST_GITHUB_APP_WEBHOOK_SECRET`, which is the secret of the
      single Tuist App registered on github.com.

  Strategy: gather every row that could plausibly own the request
  (matching `installation.id` from the body and/or the App ID from
  `installation.app_id` / `X-GitHub-Hook-Installation-Target-ID`) and
  iterate them, computing the HMAC of the raw body against each row's
  `webhook_secret`. The row whose signature matches GitHub's is the
  one that owns the request — `webhook_secret` is the natural
  disambiguator because it's a per-row cryptographic capability, so
  even when the schema permits two rows to share an
  `(installation_id, app_id)` pair across different `client_url`s
  (the composite unique index is per host), the right row is the
  unique one whose secret verifies.

  github.com webhooks have no matching per-installation row (their
  `webhook_secret` is nil), so they fall through to the env var; HMAC
  verification then runs against that.
  """
  def resolve_webhook_secret(conn) do
    body = conn.body_params
    installation_id = body_get(body, ["installation", "id"])
    app_id = app_id_from_request(conn, body)

    case find_matching_installation(conn, installation_id, app_id) do
      {:ok, installation, secret} ->
        {:ok, secret, assign(conn, :github_installation, installation)}

      :error ->
        # No per-installation row matches. Fall back to the env var so
        # github.com webhooks (and any unsigned-by-us deliveries) still
        # get HMAC-checked.
        raw_body = conn.assigns[:raw_body] |> List.wrap() |> IO.iodata_to_binary()
        signature = conn |> get_req_header("x-hub-signature-256") |> List.first()

        Enum.find(
          Environment.github_app_webhook_secrets(),
          Environment.github_app_webhook_secret(),
          &webhook_signature_matches?(raw_body, &1, signature)
        )
    end
  end

  defp find_matching_installation(_conn, nil, nil), do: :error

  defp find_matching_installation(conn, installation_id, app_id) do
    raw_body = conn.assigns[:raw_body] |> List.wrap() |> IO.iodata_to_binary()
    signature = conn |> get_req_header("x-hub-signature-256") |> List.first()

    installation_id = installation_id && to_string(installation_id)
    app_id = app_id && to_string(app_id)
    # The context reloads GHES credentials by primary key so cached candidate
    # discovery cannot bypass emergency revocation on another replica.
    candidates = VCS.list_github_app_installations_for_webhook(installation_id, app_id)

    match_signature(candidates, raw_body, signature)
  end

  # Each row accepts its current webhook secret and, for an hour after a
  # rotation, the one it replaced.
  defp match_signature(candidates, raw_body, signature) do
    Enum.find_value(candidates, :error, fn installation ->
      installation
      |> GitHubAppInstallation.accepted_webhook_secrets()
      |> Enum.find(&webhook_signature_matches?(raw_body, &1, signature))
      |> case do
        nil -> nil
        secret -> {:ok, installation, secret}
      end
    end)
  end

  defp webhook_signature_matches?(_raw_body, _secret, nil), do: false

  defp webhook_signature_matches?(raw_body, secret, signature) do
    expected =
      "sha256=" <>
        (:hmac
         |> :crypto.mac(:sha256, secret, raw_body)
         |> Base.encode16(case: :lower))

    Plug.Crypto.secure_compare(signature, expected)
  end

  # Looks up the installation by `installation_id`, disambiguating with
  # the App ID from the body or the `X-GitHub-Hook-Installation-Target-ID`
  # header. The composite unique index on
  # `(client_url, installation_id)` means two GitHub instances can have
  # rows sharing an `installation_id`, so a disambiguator is required.
  #
  # Three branches, depending on what we know about the App ID:
  #
  #   * Request App ID matches `Environment.github_app_id()` → it's a
  #     github.com webhook. github.com rows leave `app_id` NULL (the
  #     runtime falls back to `TUIST_GITHUB_APP_*` env vars), so an
  #     `app_id = ?` filter would miss them. Pin by
  #     `client_url='https://github.com'`.
  #
  #   * `Environment.github_app_id()` is `nil` (self-hosted instance
  #     without a configured github.com App ID) → we can't tell the
  #     two cases apart from the header alone. Try the github.com row
  #     first, fall back to an `app_id` lookup. github.com is the more
  #     common deployment, so the first try usually wins.
  #
  #   * Otherwise → it's a GHES App registered via the manifest flow.
  #     Pin by `app_id`. (Cross-instance `app_id` collisions on the
  #     same `installation_id` are theoretically possible but require
  #     two unrelated GHES instances to assign overlapping numeric IDs
  #     to the Apps registered for this Tuist deployment; the schema
  #     allows it but the chance is very low. If it ever happens, the
  #     HMAC step at `resolve_webhook_secret/1` is the next-line
  #     disambiguator — only one row's `webhook_secret` will verify.)
  defp lookup_installation_by_id(conn, body, installation_id) do
    case conn.assigns[:github_installation] do
      nil ->
        lookup_installation_by_id_uncached(conn, body, installation_id)

      installation ->
        # `resolve_webhook_secret/1` already picked the row by HMAC
        # verification — trust that result rather than redoing a
        # potentially-ambiguous DB lookup here. We deliberately do NOT
        # gate this on `installation.installation_id == installation_id`
        # because the manifest-flow bootstrap race (the `installation.created`
        # webhook arriving before the redirect-driven setup callback)
        # leaves the row's `installation_id` nil while the body carries
        # the freshly-assigned one. Falling through to a DB lookup keyed
        # on the body's id would miss the pending row entirely.
        {:ok, installation}
    end
  end

  defp lookup_installation_by_id_uncached(conn, body, installation_id) do
    case app_id_from_request(conn, body) do
      nil ->
        VCS.get_github_app_installation_by_installation_id(installation_id)

      app_id ->
        app_id_string = to_string(app_id)
        env_app_id = Environment.github_app_id()

        cond do
          env_app_id == app_id_string ->
            VCS.get_github_app_installation_by_installation_id(
              installation_id,
              client_url: VCS.default_client_url()
            )

          is_nil(env_app_id) ->
            github_com_or_app_id_lookup(installation_id, app_id_string)

          true ->
            VCS.get_github_app_installation_by_installation_id(
              installation_id,
              app_id: app_id_string
            )
        end
    end
  end

  defp github_com_or_app_id_lookup(installation_id, app_id) do
    case VCS.get_github_app_installation_by_installation_id(
           installation_id,
           client_url: VCS.default_client_url()
         ) do
      {:ok, _} = ok ->
        ok

      {:error, :not_found} ->
        VCS.get_github_app_installation_by_installation_id(installation_id, app_id: app_id)
    end
  end

  defp app_id_from_request(conn, body) do
    body_get(body, ["installation", "app_id"]) ||
      conn |> get_req_header("x-github-hook-installation-target-id") |> List.first()
  end

  defp body_get(body, [a, b]) do
    get_in(body, [a, b]) || get_in(body, [String.to_existing_atom(a), String.to_existing_atom(b)])
  rescue
    ArgumentError -> nil
  end

  def handle(conn, params) do
    event_type = conn |> get_req_header("x-github-event") |> List.first()

    case event_type do
      "installation" ->
        handle_installation(conn, params)

      "check_run" ->
        handle_check_run(conn, params)

      "workflow_job" ->
        handle_workflow_job(conn, params)

      "workflow_run" ->
        handle_workflow_run(conn, params)

      event when event in ["push", "pull_request"] ->
        handle_repository_event(conn, event, params)

      _ ->
        conn
        |> put_status(:ok)
        |> json(%{status: "ok"})
    end
  end

  # Hand off to the `:webhooks` Oban queue and acknowledge to
  # GitHub immediately. The synchronous variant of this handler
  # (account lookup + K8s LIST + ClickHouse INSERT inside the
  # request) caused the 2026-05-19 incident: every webhook held
  # a Phoenix worker for the full 10 s GitHub timeout while
  # downstream stalled, so the HTTP body-read pool saturated and
  # the ingress started 5xx-ing.
  #
  # Failure modes after this change:
  #
  #   * Payload missing `installation.id` → 200 OK, no enqueue.
  #     GitHub won't redeliver and there's nothing to dispatch
  #     against — same shape as the previous `:ignored` branch.
  #   * `Oban.insert/1` returns `{:error, _}` → 503 so GitHub
  #     retries. Only triggers if PG is unreachable, which
  #     would have us 503-ing anyway.
  #   * Worker errors → Oban retries with backoff up to
  #     `max_attempts`. The HTTP layer is done.
  # Actions that the dispatch pipeline persists or claims against.
  # `waiting` is GitHub's self-hosted-runner state for jobs waiting
  # on capacity, so it must reach the worker even though the UI labels
  # the same job as queued. `in_progress` is the first event carrying
  # the `runner_name` GitHub actually placed the job on — the only
  # real-time proof of the runner↔job binding, which the worker binds
  # onto the runner's claim and session so metrics attribute to the
  # job that ran. Any remaining action falls through to the catch-all
  # `:ignored` branch in the worker; short-circuiting those here
  # removes the Oban.insert (and its Postgres write) for events the
  # worker would discard anyway.
  @dispatchable_workflow_job_actions ~w(queued waiting completed)

  # `in_progress` is the only action we admit conditionally. It carries the
  # `runner_name` GitHub actually placed the job on — the sole real-time
  # proof of the runner↔job binding — but it also fires for every job of
  # every installation, including VCS-only customers whose jobs run on
  # GitHub-hosted runners and can never match one of our claims. Admitting
  # it unconditionally would restore exactly the per-event Oban insert this
  # short-circuit exists to avoid, for traffic that always ends in
  # `:unknown_runner`. `workflow_job.labels` is in the payload here, so a
  # job that cannot possibly target a Tuist pool is dropped at the door and
  # the binding is kept only for jobs that can actually match.
  @tuist_runner_label_prefix "tuist-"

  defp dispatchable_workflow_job?("in_progress", %{"workflow_job" => %{} = workflow_job}) do
    workflow_job
    |> Map.get("labels")
    |> List.wrap()
    |> Enum.any?(fn label ->
      is_binary(label) and String.starts_with?(String.downcase(label), @tuist_runner_label_prefix)
    end)
  end

  defp dispatchable_workflow_job?(action, %{"workflow_job" => %{}}), do: action in @dispatchable_workflow_job_actions

  # GitHub occasionally delivers `workflow_job` events whose `workflow_job` is null.
  defp dispatchable_workflow_job?(_action, _params), do: false

  defp handle_workflow_job(conn, params) do
    installation_id =
      case params do
        %{"installation" => %{"id" => id}} when is_integer(id) -> id
        _ -> nil
      end

    delivery_guid = conn |> get_req_header("x-github-delivery") |> List.first()
    action = Map.get(params, "action")

    cond do
      is_nil(installation_id) ->
        conn |> put_status(:ok) |> json(%{status: "ok"})

      not dispatchable_workflow_job?(action, params) ->
        conn |> put_status(:ok) |> json(%{status: "ok"})

      true ->
        enqueue_dispatch(conn, params, installation_id, delivery_guid)
    end
  end

  defp enqueue_dispatch(conn, params, installation_id, delivery_guid) do
    args = Map.merge(%{"installation_id" => installation_id}, bound_account_args(conn))
    meta = %{"payload" => params, "delivery_guid" => delivery_guid}

    case args |> DispatchWorker.new(meta: meta) |> Oban.insert() do
      {:ok, _job} ->
        conn |> put_status(:ok) |> json(%{status: "ok"})

      {:error, reason} ->
        Logger.warning("runners: failed to enqueue dispatch worker; returning 503",
          reason: inspect(reason)
        )

        conn
        |> put_status(:service_unavailable)
        |> json(%{status: "error", reason: "transient"})
    end
  end

  # GitHub sends `requested` when it creates a run attempt, before the run's
  # jobs are queued. The run's cache scope inputs are stored so the jobs' Actions
  # cache and cache volumes need not ask GitHub's API (`Tuist.Runners.WorkflowRuns`).
  defp handle_workflow_run(conn, params) do
    with %{"action" => "requested", "installation" => %{"id" => installation_id}} when is_integer(installation_id) <-
           params,
         %{} = run <- WorkflowRuns.from_webhook(params) do
      args = Map.merge(%{"run" => run, "installation_id" => installation_id}, bound_account_args(conn))
      meta = %{"delivery_guid" => conn |> get_req_header("x-github-delivery") |> List.first()}

      case args |> RecordWorkflowRunWorker.new(meta: meta) |> Oban.insert() do
        {:ok, _job} ->
          conn |> put_status(:ok) |> json(%{status: "ok"})

        {:error, reason} ->
          Logger.warning("runners: failed to enqueue workflow run; returning 503", reason: inspect(reason))
          conn |> put_status(:service_unavailable) |> json(%{status: "error", reason: "transient"})
      end
    else
      _ -> conn |> put_status(:ok) |> json(%{status: "ok"})
    end
  end

  # What can start checks. The worker finds the installation's account and
  # drops the event when it has no checks.
  defp handle_repository_event(conn, event, params) do
    with %{"installation" => %{"id" => installation_id}} when is_integer(installation_id) <- params,
         %{} = args <- StartRunWorker.args_from_webhook(event, params) do
      args = Map.merge(Map.put(args, "installation_id", installation_id), bound_account_args(conn))

      case args |> StartRunWorker.new() |> Oban.insert() do
        {:ok, _job} ->
          conn |> put_status(:ok) |> json(%{status: "ok"})

        {:error, reason} ->
          Logger.warning("checks: failed to enqueue repository event; returning 503", reason: inspect(reason))
          conn |> put_status(:service_unavailable) |> json(%{status: "error", reason: "transient"})
      end
    else
      _ -> conn |> put_status(:ok) |> json(%{status: "ok"})
    end
  end

  # A delivery signed with an installation row's own secret (GitHub
  # Enterprise Server) comes from a server its customer runs, so every body
  # field, the installation id and repository owner included, is the
  # sender's choice. The dispatch worker then takes the account from that
  # row. github.com deliveries are signed with the Tuist App's secret, so
  # their installation id is GitHub's word and the worker resolves from it.
  defp bound_account_args(conn) do
    case conn.assigns[:github_installation] do
      nil -> %{}
      installation -> %{"account_id" => installation.account_id}
    end
  end

  defp handle_installation(conn, %{"action" => "deleted", "installation" => %{"id" => installation_id}} = params) do
    {:ok, _} = delete_github_app_installation(conn, params, installation_id)

    conn
    |> put_status(:ok)
    |> json(%{status: "ok"})
  end

  defp handle_installation(
         conn,
         %{"action" => "created", "installation" => %{"id" => installation_id, "html_url" => html_url}} = params
       ) do
    case update_github_app_installation_html_url_with_retry(conn, params, installation_id, html_url) do
      {:ok, _} ->
        conn
        |> put_status(:ok)
        |> json(%{status: "ok"})

      {:error, :not_found_after_retries} ->
        # After retries, the installation still doesn't exist. This indicates a broken user flow:
        # 1. The setup callback failed or was never called
        # 2. The user closed the browser before completing setup
        # 3. Network issues prevented the redirect
        # This means the installation exists in GitHub but not in our database,
        # creating an orphaned installation that requires manual reconciliation.
        Logger.error(
          "GitHub installation.created webhook for installation_id=#{installation_id} but installation not found after retries. Setup callback may have failed. Manual intervention may be required."
        )

        conn
        |> put_status(:ok)
        |> json(%{status: "ok"})
    end
  end

  # Jobs parked because the installation lacked a permission the App
  # requests can run now.
  defp handle_installation(conn, %{"action" => "new_permissions_accepted", "installation" => %{"id" => installation_id}})
       when is_integer(installation_id) do
    Dispatch.release_dispatch_holds(installation_id, bound_account_args(conn)["account_id"])

    conn
    |> put_status(:ok)
    |> json(%{status: "ok"})
  end

  defp handle_installation(conn, _params) do
    conn
    |> put_status(:ok)
    |> json(%{status: "ok"})
  end

  defp handle_check_run(
         conn,
         %{
           "action" => "requested_action",
           "check_run" => %{"id" => check_run_id, "name" => "tuist/bundle-size"} = check_run,
           "requested_action" => %{"identifier" => "accept_bundle_size"},
           "installation" => %{"id" => installation_id},
           "repository" => %{"full_name" => repository_full_name}
         } = params
       ) do
    installation_id = to_string(installation_id)
    sender = sender_from_params(params)

    with {:ok, installation} <- lookup_installation_by_id(conn, params, installation_id) do
      check_run_params = %{
        repository_full_handle: repository_full_name,
        check_run_id: check_run_id,
        installation: installation
      }

      resolve_bundle_size_approval(conn, check_run, check_run_params, sender, repository_full_name)
    end

    conn
    |> put_status(:ok)
    |> json(%{status: "ok"})
  end

  # The Approve and Reject buttons of a snapshot build's `tuist/snapshots` check run
  # (`Tuist.Snapshots.Workers.CheckRunWorker`). GitHub shows requested
  # actions only to people with write access to the repository, and the
  # build must belong to a project connected to the repository the event
  # comes from, so a check run on one repository can't approve another
  # project's build. The press must also be signed by the installation the
  # build's project is connected through: a GitHub Enterprise Server delivery is
  # signed with its own installation's secret and its body, `external_id`
  # and repository included, is whatever that server sends, so it speaks
  # only for that installation's builds.
  defp handle_check_run(
         conn,
         %{
           "action" => "requested_action",
           "check_run" => %{"name" => "tuist/snapshots" <> _, "external_id" => build_id},
           "requested_action" => %{"identifier" => action},
           "repository" => %{"full_name" => repository_full_name}
         } = params
       )
       when action in ["approve_snapshots", "reject_snapshots"] do
    with {:ok, build} <- Snapshots.get_build_by_id(build_id),
         %{repository_full_handle: handle} = vcs_connection <- build.project.vcs_connection,
         true <- signed_by_installation?(conn, vcs_connection.github_app_installation),
         true <- String.downcase(handle) == String.downcase(repository_full_name) do
      reviewer = [github_handle: sender_from_params(params).handle]

      if action == "approve_snapshots",
        do: Snapshots.approve_build(build, reviewer),
        else: Snapshots.reject_build(build, reviewer)
    end

    conn
    |> put_status(:ok)
    |> json(%{status: "ok"})
  end

  # The Accept button of a failed `tuist/coverage` check run
  # (`Tuist.Tests.Coverage.Gates.Workers.CheckRunWorker`), resolved and
  # verified as a snapshot build's review is: the check must belong to a
  # project connected through the installation that signed the press.
  defp handle_check_run(
         conn,
         %{
           "action" => "requested_action",
           "check_run" => %{"name" => "tuist/coverage" <> _, "external_id" => check_id} = check_run,
           "requested_action" => %{"identifier" => "accept_coverage"},
           "repository" => %{"full_name" => repository_full_name}
         } = params
       ) do
    sender = sender_from_params(params)

    with %{conclusion: "action_required", project: project} = check <- Gates.get_check_by_id(check_id),
         %{github_app_installation: installation} = vcs_connection <- project.vcs_connection,
         true <- signed_by_installation?(conn, installation) do
      authorization =
        if same_repository?(vcs_connection.repository_full_handle, repository_full_name),
          do: Gates.authorize_acceptance(project, sender),
          else: {:error, :repository_mismatch}

      case authorization do
        :ok ->
          {:ok, _check} =
            Gates.accept(check, %{handle: sender.handle, user_github_id: attributable_sender(conn, sender).id})

        {:error, reason} ->
          refuse_coverage(check, check_run, installation, repository_full_name, coverage_refusal(sender, reason))
      end
    end

    conn
    |> put_status(:ok)
    |> json(%{status: "ok"})
  end

  defp handle_check_run(conn, _params) do
    conn
    |> put_status(:ok)
    |> json(%{status: "ok"})
  end

  # `resolve_webhook_secret/1` assigns the row whose own secret verified the
  # delivery; with none assigned, the Tuist App's secret did, which signs for
  # exactly the installations that have no secret of their own.
  defp signed_by_installation?(conn, %GitHubAppInstallation{} = installation) do
    case conn.assigns[:github_installation] do
      nil -> is_nil(installation.webhook_secret)
      signer -> signer.id == installation.id
    end
  end

  defp signed_by_installation?(_conn, _installation), do: false

  # The approval is attributed to a Tuist user through the sender's GitHub
  # sign-in identity, which is a github.com account. A GitHub Enterprise
  # Server press (signed by its own installation row) carries that server's
  # numeric user id, which says nothing about github.com accounts, so it
  # keeps only the handle.
  defp attributable_sender(conn, sender) do
    case conn.assigns[:github_installation] do
      nil -> sender
      _ghes -> %{sender | id: nil}
    end
  end

  defp sender_from_params(%{"sender" => %{"id" => id, "login" => login}}), do: %{id: to_string(id), handle: login}
  defp sender_from_params(_params), do: %{id: nil, handle: nil}

  # GitHub replaces a check run's `output` wholesale on update rather than
  # merging, so anything we send has to carry the size report with it or the
  # report is gone. The refusal is separated from it by a rule we own, which
  # also lets a repeated press replace the previous refusal instead of
  # stacking them.
  @refusal_separator "\n\n---\n\n"

  # A check run with no `external_id` predates the stamping and carries no
  # bundle reference, so the project it belongs to is unknowable. Rather than
  # accept those unconditionally, which would leave every pull request open at
  # deploy time permanently unguarded, ask whether any project backed by this
  # repository restricts approvals at all. Where none does, the answer would
  # have been "accept" anyway; where one does, somebody asked for a gate and
  # an unverifiable press should not pass it.
  #
  # A check run that does carry an id is a different case. Failing to resolve
  # it means the bundle read came back empty, or the bundle's project is not
  # connected through the installation that signed the press, not that the
  # project has no policy. `bundles` lives in ClickHouse, where a read is not guaranteed to
  # see a recent write, and a bundle can also age out of retention, so this is
  # reachable without anyone doing anything wrong. It leaves the check failing
  # and invites another press.
  defp resolve_bundle_size_approval(conn, check_run, check_run_params, sender, repository_full_name) do
    case check_run["external_id"] do
      bundle_id when is_binary(bundle_id) and bundle_id != "" ->
        authorize_stamped_check_run(conn, bundle_id, check_run, check_run_params, sender, repository_full_name)

      _ ->
        authorize_unstamped_check_run(check_run, check_run_params, sender, repository_full_name)
    end
  end

  defp authorize_stamped_check_run(conn, bundle_id, check_run, check_run_params, sender, repository_full_name) do
    case project_for_bundle(conn, bundle_id, repository_full_name) do
      {:ok, project} ->
        case Bundles.authorize_bundle_size_approval(project, sender) do
          :ok ->
            Bundles.record_bundle_size_approval(%{
              bundle_id: bundle_id,
              project_id: project.id,
              sender: attributable_sender(conn, sender)
            })

            accept_bundle_size(check_run_params, sender)

          {:error, reason} ->
            reject_bundle_size(check_run_params, check_run, sender, reason)
        end

      {:error, :not_found} ->
        reject_bundle_size(check_run_params, check_run, sender, :bundle_not_found)

      {:error, :repository_mismatch} ->
        reject_bundle_size(check_run_params, check_run, sender, :repository_mismatch)
    end
  end

  defp authorize_unstamped_check_run(check_run, check_run_params, sender, repository_full_name) do
    if repository_restricts_bundle_size_approvals?(repository_full_name) do
      reject_bundle_size(check_run_params, check_run, sender, :check_run_predates_policy)
    else
      accept_bundle_size(check_run_params, sender)
    end
  end

  defp repository_restricts_bundle_size_approvals?(repository_full_name) do
    repository_full_name
    |> Projects.projects_by_vcs_repository_full_handle(preload: [])
    |> Enum.any?(&(&1.bundle_size_approval_policy != :everyone))
  end

  # The `external_id` is the sender's word, like the rest of a GitHub
  # Enterprise Server body, so a bundle counts only when its project is
  # connected through the installation that signed the press and to the
  # repository the press comes from, as for snapshot reviews. Any other
  # bundle is treated as unmatched: nothing is recorded for it.
  defp project_for_bundle(conn, bundle_id, repository_full_name) do
    with project_id when is_integer(project_id) <- Bundles.get_bundle_project_id(bundle_id),
         %Project{} = project <- Projects.get_project_by_id(project_id),
         project = Repo.preload(project, vcs_connection: :github_app_installation),
         %{github_app_installation: installation} <- project.vcs_connection,
         true <- signed_by_installation?(conn, installation) do
      if same_repository?(project.vcs_connection.repository_full_handle, repository_full_name),
        do: {:ok, project},
        else: {:error, :repository_mismatch}
    else
      _ -> {:error, :not_found}
    end
  end

  defp same_repository?(handle, full_name) when is_binary(full_name),
    do: String.downcase(handle) == String.downcase(full_name)

  defp same_repository?(_handle, _full_name), do: false

  defp accept_bundle_size(check_run_params, sender) do
    VCS.update_check_run(
      Map.merge(check_run_params, %{
        conclusion: "success",
        output: %{
          title: "Bundle size increase accepted",
          summary: accepted_summary(sender)
        }
      })
    )
  end

  # Leaves the check run failing and re-sends the action so whoever is
  # allowed to accept still has a button to press, with the size report still
  # under it so they can see what they would be accepting.
  defp reject_bundle_size(check_run_params, check_run, sender, reason) do
    VCS.update_check_run(
      Map.merge(check_run_params, %{
        conclusion: "action_required",
        output: %{
          title: existing_output(check_run, "title") || "Bundle size increase not accepted",
          summary: summary_with_refusal(existing_output(check_run, "summary"), rejected_summary(sender, reason))
        },
        actions: [
          %{
            label: "Accept",
            description: "Accept the bundle size increase",
            identifier: "accept_bundle_size"
          }
        ]
      })
    )
  end

  # Keeps the check failing with its report and the button, for someone who
  # may accept it.
  defp refuse_coverage(check, check_run, installation, repository_full_name, refusal) do
    VCS.update_check_run(%{
      repository_full_handle: repository_full_name,
      check_run_id: check.github_check_run_id,
      installation: installation,
      conclusion: "action_required",
      output: %{
        title: existing_output(check_run, "title") || "Coverage not accepted",
        summary: summary_with_refusal(existing_output(check_run, "summary"), refusal)
      },
      actions: [CheckRunWorker.accept_button()]
    })
  end

  defp coverage_refusal(sender, :repository_mismatch), do: rejected_summary(sender, :repository_mismatch)

  defp coverage_refusal(sender, :not_an_approver) do
    "#{who(sender)} is not allowed to accept coverage for this project. A project admin can change who is, under Settings > Code coverage in Tuist."
  end

  defp existing_output(%{"output" => output}, key) when is_map(output) do
    case output[key] do
      value when is_binary(value) and value != "" -> value
      _ -> nil
    end
  end

  defp existing_output(_check_run, _key), do: nil

  defp summary_with_refusal(nil, refusal), do: refusal

  defp summary_with_refusal(existing, refusal) do
    case existing |> String.split(@refusal_separator) |> List.first() |> String.trim() do
      "" -> refusal
      report -> report <> @refusal_separator <> refusal
    end
  end

  defp accepted_summary(%{handle: nil}), do: "The bundle size increase was manually accepted."
  defp accepted_summary(%{handle: handle}), do: "The bundle size increase was accepted by @#{handle}."

  defp rejected_summary(_sender, :bundle_not_found) do
    "This check run could not be matched to its bundle, so who may accept could not be checked. Press Accept again in a moment."
  end

  # A repository renamed or transferred on GitHub keeps its check runs, which
  # then arrive under the new name while the project still names the old one.
  # Pressing again can't help, so say what to change instead.
  defp rejected_summary(_sender, :repository_mismatch) do
    "This check run's repository is not the one this project is connected to in Tuist. If the repository was renamed or transferred, reconnect it to the project under Settings > Integrations in Tuist, then press Accept again."
  end

  defp rejected_summary(_sender, :check_run_predates_policy) do
    "This check run was created before approvals were restricted for this repository, so who may accept cannot be checked. Push a new commit to get a check run that can be."
  end

  defp rejected_summary(sender, :not_an_approver) do
    "#{who(sender)} is not allowed to accept bundle size increases for this project. A project admin can change who is, under Settings > Bundles in Tuist."
  end

  # Any denial reason without its own wording still has to produce a check run
  # update: falling through to a FunctionClauseError here would 500 the
  # webhook and leave the check run without the button it needs.
  defp rejected_summary(sender, _reason) do
    "#{who(sender)} is not allowed to accept bundle size increases for this project."
  end

  defp who(%{handle: nil}), do: "This GitHub account"
  defp who(%{handle: handle}), do: "@#{handle}"

  defp delete_github_app_installation(conn, body, installation_id) do
    case lookup_installation_by_id(conn, body, installation_id) do
      {:ok, github_app_installation} ->
        VCS.delete_github_app_installation(github_app_installation)

      {:error, :not_found} ->
        {:ok, :already_deleted}
    end
  end

  defp update_github_app_installation_html_url(conn, body, installation_id, html_url) do
    case lookup_installation_by_id(conn, body, installation_id) do
      {:ok, github_app_installation} ->
        # Manifest-flow bootstrap race: when this webhook arrives before
        # the redirect-driven setup callback has filled the row's
        # `installation_id`, fill it from the body alongside the
        # html_url. Without this, the pending row stays orphaned with
        # `installation_id: nil` because the setup callback's
        # update path never runs (the user's browser already redirected
        # past it).
        attrs =
          if is_nil(github_app_installation.installation_id) do
            %{html_url: html_url, installation_id: to_string(installation_id)}
          else
            %{html_url: html_url}
          end

        VCS.update_github_app_installation(github_app_installation, attrs)

      {:error, :not_found} ->
        {:error, :not_found}
    end
  end

  defp update_github_app_installation_html_url_with_retry(conn, body, installation_id, html_url, attempt \\ 1) do
    max_attempts = 3
    retry_delay_ms = 1000

    case update_github_app_installation_html_url(conn, body, installation_id, html_url) do
      {:ok, result} ->
        {:ok, result}

      {:error, :not_found} when attempt < max_attempts ->
        Logger.info(
          "GitHub installation not found for installation_id=#{installation_id}, attempt #{attempt}/#{max_attempts}. Retrying in #{retry_delay_ms}ms..."
        )

        Process.sleep(retry_delay_ms)
        update_github_app_installation_html_url_with_retry(conn, body, installation_id, html_url, attempt + 1)

      {:error, :not_found} ->
        {:error, :not_found_after_retries}
    end
  end
end
