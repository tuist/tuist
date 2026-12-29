defmodule Tuist.Sandboxes.AmpOrbs do
  @moduledoc """
  Amp's self-hosted Orb dispatch contract on the sandbox substrate.

  The database owns the account-scoped Orb identity. The same cluster lock
  used by sandbox lifecycle operations serializes dispatch, including the
  first create, across web replicas. The unique index is the final identity
  fence. Amp sends pause when a thread goes idle; a running Orb whose
  guest stays quiet for ten minutes is paused as if it had (`pause_idle/2`),
  in case Amp's pause never arrives.

  Project snapshots: a pause carrying Amp's `snapshot_id` syncs the guest's
  disks and saves them as a `Tuist.Sandboxes.DiskSnapshot` on the Orb's
  node; a spawn of a new Orb carrying a `snapshot_id` the account has saved
  is cloned from it, so Amp skips the project's setup. Amp records the
  snapshot when the pause succeeds, so a failed save fails the pause (the
  Orb still pauses) instead of leaving Amp a snapshot Tuist never saved.

  An Orb paused long enough is archived to object storage by
  `Tuist.Sandboxes.Archives`; a spawn restores it and a pause leaves it
  archived. A pause of an archived Orb that asks for a snapshot fails,
  since a snapshot needs the disks on a node.
  """

  import Ecto.Query

  alias Tuist.Accounts.Account
  alias Tuist.Repo
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.AmpIntegration
  alias Tuist.Sandboxes.Archives
  alias Tuist.Sandboxes.ClaudeCodeSnapshots
  alias Tuist.Sandboxes.DiskSnapshots
  alias Tuist.Sandboxes.Egress
  alias Tuist.Sandboxes.EgressPolicies
  alias Tuist.Sandboxes.Events
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Sandboxes.Workers.CaptureAmpCreatorWorker
  alias Tuist.Sandboxes.Workers.PauseRestoredOrbWorker
  alias Tuist.Sandboxes.Xcode

  require Logger

  # The orb types a managed provider offers. An account administrator adds
  # these names under Orb types in Amp's provider settings; Amp passes the
  # thread's type to every spawn as `ORB_TYPE`, and a thread keeps it for
  # life. Threads created before the provider had types arrive without one
  # and get `linux`. The Linux types mirror Amp's own orb sizes
  # (https://ampcode.com/docs/orbs/sizes-and-costs), and `linux` is
  # `linux-medium`, Amp's default. An existing Orb keeps the shape it was
  # created with.
  #
  # Every Linux Orb bursts into its node's idle cores and is guaranteed, and
  # billed for at least, a quarter vCPU per GiB of its memory
  # (`Sandbox.guaranteed_cpu_milli/1`).
  #
  # `macos` boots the default Xcode. Each other Xcode macOS sandboxes serve is
  # a type named after its template, `macos-xcode-<xcode-dashes>` (such as
  # `macos-xcode-26-1-1`), with the `macos` shape.
  @orb_types %{
    "linux" => %{platform: :linux, template: "default", vcpus: 4, memory_mb: 8192, workspace_gb: 10},
    "linux-tiny" => %{platform: :linux, template: "default", vcpus: 1, memory_mb: 2048, workspace_gb: 10},
    "linux-small" => %{platform: :linux, template: "default", vcpus: 2, memory_mb: 4096, workspace_gb: 10},
    "linux-medium" => %{platform: :linux, template: "default", vcpus: 4, memory_mb: 8192, workspace_gb: 10},
    "linux-large" => %{platform: :linux, template: "default", vcpus: 8, memory_mb: 16_384, workspace_gb: 10},
    "linux-xxlarge" => %{platform: :linux, template: "default", vcpus: 16, memory_mb: 32_768, workspace_gb: 10},
    "linux-3xlarge" => %{platform: :linux, template: "default", vcpus: 16, memory_mb: 45_056, workspace_gb: 10},
    "macos" => %{platform: :darwin, template: "macos", vcpus: 8, memory_mb: 8192, workspace_gb: 30}
  }

  @xcode_orb_type ~r/\Amacos-xcode-[0-9]+(-[0-9]+)*\z/

  @doc "The Orb types an administrator can add in Amp: the fixed ones and one per served Xcode."
  def orb_types do
    xcode_types = Enum.map(Xcode.versions(), &Xcode.template/1)
    (Map.keys(@orb_types) ++ xcode_types) |> Enum.uniq() |> Enum.sort()
  end

  @doc """
  The platform and shape of an Orb type; `nil` is a thread without one. A
  `macos-xcode-*` type is accepted even after its Xcode stops being served,
  so its threads' Orbs still resume; a new Orb of it finds no host with the
  template.
  """
  def orb_type(nil), do: orb_type("linux")

  def orb_type(name) do
    case Map.fetch(@orb_types, name) do
      {:ok, shape} ->
        {:ok, shape}

      :error ->
        if Regex.match?(@xcode_orb_type, name),
          do: {:ok, %{@orb_types["macos"] | template: name}},
          else: {:error, :unknown_orb_type}
    end
  end

  def dispatch(account, orb_id, params) do
    Sandboxes.with_sandbox_lock(
      "amp:#{account.id}:#{orb_id}",
      fn ->
        sandbox = Repo.get_by(Sandbox, account_id: account.id, amp_orb_id: orb_id)

        if conflicting_integration?(sandbox, params) do
          {:error, :orb_conflict}
        else
          dispatch_operation(account, orb_id, sandbox, params)
        end
      end,
      wait: false
    )
  end

  defp conflicting_integration?(nil, _params), do: false
  defp conflicting_integration?(sandbox, %{amp_integration_id: id}), do: sandbox.amp_integration_id != id
  defp conflicting_integration?(_sandbox, _params), do: false

  defp dispatch_operation(account, orb_id, sandbox, %{operation: "spawn"} = params) do
    work_id = "amp:" <> orb_id

    created? = match?(nil, sandbox) or match?(%Sandbox{state: :error, node_name: nil}, sandbox)

    with {:ok, sandbox} <- find_or_create(account, orb_id, sandbox, params),
         {:ok, sandbox} <- Sandboxes.prepare_residency(sandbox, work_id, created: created?),
         :ok <- hold(sandbox, work_id) do
      bootstrap(account, sandbox, params)
    end
  end

  # A repeated pause/delete of an absent Orb is successful. Never create a
  # sandbox to satisfy a cleanup job or silently replace an errored disk.
  defp dispatch_operation(_account, _orb_id, nil, _params), do: {:ok, nil}

  defp dispatch_operation(_account, _orb_id, sandbox, %{operation: "delete"}) do
    with {:ok, _deleted} <- Sandboxes.delete(sandbox), do: {:ok, nil}
  end

  # Pausing an archived Orb has nothing left to do: its disks are in object
  # storage. A disk snapshot needs them on a node, so a pause that asks for
  # one fails rather than let Amp record a snapshot that was never saved.
  defp dispatch_operation(_account, _orb_id, %Sandbox{state: :archived} = sandbox, %{operation: "pause"} = params) do
    if snapshot_id(params) do
      Logger.warning("sandboxes: cannot save an Orb project snapshot from an archived Orb", sandbox_id: sandbox.id)
      {:error, :snapshot_not_saved}
    else
      {:ok, sandbox}
    end
  end

  defp dispatch_operation(_account, _orb_id, %Sandbox{state: :paused} = sandbox, %{operation: "pause"} = params) do
    with {:ok, paused} <- Sandboxes.end_residency(sandbox) do
      save_snapshot(paused, params, orb_repository(paused))
    end
  end

  # Amp does not repeat a refused pause, and an Orb running background
  # services never looks idle to `pause_idle/2`, so a pause refused while a
  # restore's disks load is finished by `PauseRestoredOrbWorker` instead.
  defp dispatch_operation(_account, _orb_id, sandbox, %{operation: "pause"} = params) do
    with {:error, :restoring} = refused <- pause_orb(sandbox, params) do
      with {:error, reason} <-
             %{sandbox_id: sandbox.id, residency_epoch: sandbox.residency_epoch}
             |> PauseRestoredOrbWorker.new(schedule_in: 60)
             |> Oban.insert() do
        Logger.warning("sandboxes: could not queue a restored Orb's pause",
          sandbox_id: sandbox.id,
          reason: inspect(reason)
        )
      end

      refused
    end
  end

  @doc """
  Pauses an Orb whose pause Amp asked for while its restore's disks still
  loaded, unless Amp spawned it again since (each spawn starts a new
  residency, which moves `residency_epoch`). A pause without a snapshot:
  Amp saw the refusal, so it records none.
  """
  def pause_after_restore(sandbox_id, residency_epoch) do
    case Repo.get(Sandbox, sandbox_id) do
      %Sandbox{amp_orb_id: orb_id, account_id: account_id} when is_binary(orb_id) ->
        Sandboxes.with_sandbox_lock(
          "amp:#{account_id}:#{orb_id}",
          fn ->
            case Repo.get(Sandbox, sandbox_id) do
              %Sandbox{state: :running, residency_epoch: ^residency_epoch} = sandbox -> pause_orb(sandbox, %{})
              _ -> {:ok, :skipped}
            end
          end,
          wait: false
        )

      _ ->
        {:ok, :skipped}
    end
  end

  @doc """
  Pauses a running Orb whose guest has been quiet since `last_active_at`,
  as Amp's own pause would, unless a spawn or new activity came since.
  """
  def pause_idle(sandbox_id, %DateTime{} = last_active_at) do
    case Repo.get(Sandbox, sandbox_id) do
      %Sandbox{amp_orb_id: orb_id, account_id: account_id} when is_binary(orb_id) ->
        Sandboxes.with_sandbox_lock(
          "amp:#{account_id}:#{orb_id}",
          fn -> pause_if_still_idle(sandbox_id, last_active_at) end,
          wait: false
        )

      _ ->
        {:ok, :skipped}
    end
  end

  defp pause_if_still_idle(sandbox_id, last_active_at) do
    case Repo.get(Sandbox, sandbox_id) do
      %Sandbox{state: :running, last_active_at: %DateTime{} = active_at} = sandbox ->
        if DateTime.compare(active_at, last_active_at) == :eq do
          Logger.info("sandboxes: pausing an idle Orb", sandbox_id: sandbox_id, node: sandbox.node_name)
          pause_orb(sandbox, %{})
        else
          {:ok, :skipped}
        end

      _ ->
        {:ok, :skipped}
    end
  end

  # Keep the residency until the snapshot succeeds. A failed pause must not
  # make an active Orb eligible for CI reclaim. Every pause syncs the guest's
  # disks, so they alone hold every write once a disk snapshot or the
  # archive tier drops the memory image.
  defp pause_orb(sandbox, params) do
    record_setup(sandbox)
    # Read while the guest still runs; a disk snapshot keeps no processes.
    repository = if snapshot_id(params), do: orb_repository(sandbox)

    case Sandboxes.pause(sandbox) do
      {:ok, paused} -> save_snapshot(paused, params, repository)
      {:error, reason} when is_binary(reason) -> {:error, pause_refusal(reason)}
      error -> error
    end
  end

  # A warm restore keeps streaming its disks from the archive after the
  # guest runs, and the node refuses a pause until they are complete. The
  # guest stays running for a later pause or the idle-Orb pause.
  defp pause_refusal(reason) do
    if String.contains?(reason, "sandbox disks are still loading from its archive"),
      do: :restoring,
      else: reason
  end

  # A macOS host cannot see Amp's detached bootstrap, so the turn also holds
  # the VM on the host against idle eviction. A failed hold ends the turn.
  defp hold(sandbox, work_id) do
    case Sandboxes.hold_host_residency(sandbox, work_id) do
      :ok ->
        :ok

      {:error, reason} ->
        _ = Sandboxes.end_residency(sandbox)
        {:error, reason}
    end
  end

  # Amp records the snapshot once the pause succeeds and boots later Orbs
  # from it, so a save that failed must fail the pause. A macOS host saves
  # only a stopped VM's disks, so a save there also evicts the paused VM. The Orb stays paused;
  # a replayed pause tries the save again.
  #
  # An Orb whose checkout tracks a repository with a ready `[sandbox.linux]`
  # prebuild saves nothing: the pause records Amp's ID with the repository,
  # and a spawn naming the ID boots from the prebuild (`prebuild_source/2`).
  # Without a ready prebuild the ID is still recorded, so the first spawn
  # after the build finishes uses it, and the disks are saved as before.
  defp save_snapshot(sandbox, params, repository) do
    amp_snapshot_id = snapshot_id(params)

    case amp_snapshot_id && record_prebuild_snapshot(sandbox, amp_snapshot_id, repository) do
      nil -> {:ok, sandbox}
      {:ok, :prebuilt} -> {:ok, sandbox}
      :save -> save_disk_snapshot(sandbox, amp_snapshot_id)
    end
  end

  defp record_prebuild_snapshot(_sandbox, _amp_snapshot_id, nil), do: :save

  defp record_prebuild_snapshot(%Sandbox{platform: :linux} = sandbox, amp_snapshot_id, repository) do
    with %Account{} = account <- Repo.get(Account, sandbox.account_id),
         {:ok, %{} = source} <- ClaudeCodeSnapshots.orb_source(account, repository) do
      Repo.update_all(from(s in Sandbox, where: s.id == ^sandbox.id),
        set: [amp_paused_snapshot_id: amp_snapshot_id, repository: source.repository]
      )

      :ok = ClaudeCodeSnapshots.request_orb_build(source)
      if source.snapshot, do: {:ok, :prebuilt}, else: :save
    else
      _ -> :save
    end
  end

  defp record_prebuild_snapshot(_sandbox, _amp_snapshot_id, _repository), do: :save

  defp save_disk_snapshot(sandbox, amp_snapshot_id) do
    case DiskSnapshots.save(sandbox, amp_snapshot_id) do
      {:ok, _snapshot} ->
        {:ok, sandbox}

      {:error, reason} ->
        Logger.warning("sandboxes: saving an Orb project snapshot failed",
          sandbox_id: sandbox.id,
          node: sandbox.node_name,
          amp_snapshot_id: amp_snapshot_id,
          reason: inspect(reason)
        )

        {:error, :snapshot_not_saved}
    end
  end

  defp snapshot_id(params), do: Map.get(params, :snapshot_id)

  # Amp writes `.agents/setup`'s output to this log, replacing it on every
  # run, so its birth and modification times bound the run. A marker with
  # the log's modification time keeps each run from being recorded at every
  # pause; a rerun rewrites the log and is recorded again, which the
  # analytics ignore past the first. Amp also creates the log, empty, for a
  # checkout without `.agents/setup` (tuist/tuist Orbs boot from the Linux
  # prebuild instead), so an empty log is no run and records nothing. Best
  # effort: a slow or failed read only loses the measurement.
  @setup_log "/home/user/.cache/amp/logs/setup.log"
  @setup_marker "/home/user/.cache/amp/logs/.tuist-setup-recorded"
  @setup_read ~s(f=#{@setup_log}; m=#{@setup_marker}; [ -s "$f" ] || exit 0; ) <>
                ~s([ -f "$m" ] && [ ! "$f" -nt "$m" ] && exit 0; stat -c '%W %Y' "$f" && touch -r "$f" "$m")

  defp record_setup(sandbox) do
    with {:ok, %{exit_code: 0, stdout: stdout}} <-
           Sandboxes.exec_running(sandbox, ["sh", "-c", @setup_read], cwd: "/", timeout_ms: 5_000),
         [started, finished] <- String.split(stdout),
         {started_s, ""} <- Integer.parse(started),
         {finished_s, ""} <- Integer.parse(finished) do
      Events.record_setup(sandbox, started_s, finished_s)
    end

    :ok
  end

  defp find_or_create(account, orb_id, nil, params) do
    attrs =
      params
      |> Map.take([:platform, :template, :vcpus, :memory_mb, :workspace_gb, :amp_integration_id])
      |> Map.put(:amp_orb_id, orb_id)
      |> Map.put(:amp_base_snapshot_id, snapshot_id(params))

    # A repository with a `[sandbox.linux]` prebuild boots its Orbs from that
    # prebuild; until one is ready, from Amp's own snapshot as before.
    source = prebuild_source(account, params)
    prebuild = source && source.snapshot
    snapshot = prebuild || disk_snapshot(account, attrs, params)
    # The lineage its copies are placed by, which a save of this Orb inherits.
    lineage_id = (snapshot && snapshot.lineage_id) || attrs.amp_base_snapshot_id

    attrs =
      attrs
      |> Map.put(:amp_snapshot_lineage_id, lineage_id)
      |> Map.put(:repository, source && source.repository)
      |> Map.put(:agent_hosts, Egress.agent_hosts(:amp, amp_url(params)))
      |> Map.merge(egress_attrs(account, params))

    Sandboxes.create_sandbox(account, attrs, from_disk_snapshot: snapshot)
  end

  # Placement refusal leaves an error row with no node. It is safe to retry
  # that allocation; errors on a placed sandbox retain its disks for repair.
  defp find_or_create(account, orb_id, %Sandbox{state: :error, node_name: nil} = sandbox, params) do
    with {:ok, _deleted} <- Sandboxes.delete(sandbox), do: find_or_create(account, orb_id, nil, params)
  end

  # An Orb keeps the platform it was created on. A spawn asking for another
  # one (a type renamed in Amp, or a provider pointed at another catalog)
  # must not boot the wrong guest or migrate its disks.
  defp find_or_create(_account, _orb_id, sandbox, %{platform: platform}) when not is_nil(platform) do
    if to_string(sandbox.platform) == to_string(platform),
      do: {:ok, sandbox},
      else: {:error, :orb_type_mismatch}
  end

  defp find_or_create(_account, _orb_id, sandbox, _params), do: {:ok, sandbox}

  # A project snapshot's own policy doesn't carry over: Amp picks the snapshot,
  # the account's administrators the policy. An Orb of a provider the account
  # runs itself has no integration, so it gets the account's default.
  defp egress_attrs(account, params) do
    integration = if id = Map.get(params, :amp_integration_id), do: Repo.get(AmpIntegration, id)

    EgressPolicies.agent_attrs(
      integration || %{account_id: account.id, egress_policy_id: nil},
      Map.get(params, :platform) || :linux
    )
  end

  defp amp_url(params), do: Map.get(params, :amp_url, "https://ampcode.com")

  # Amp's spawn names no repository, only its project snapshot ID. A Linux
  # Orb that paused with that ID recorded the repository its checkout tracks
  # (`save_snapshot/3`), so the ID leads to the repository and its prebuild.
  # Asks for a build when the prebuild is missing or past its schedule.
  defp prebuild_source(account, params) do
    with :linux <- Map.get(params, :platform),
         amp_snapshot_id when is_binary(amp_snapshot_id) <- snapshot_id(params),
         repository when is_binary(repository) <- paused_repository(account.id, amp_snapshot_id),
         {:ok, %{} = source} <- ClaudeCodeSnapshots.orb_source(account, repository) do
      :ok = ClaudeCodeSnapshots.request_orb_build(source)
      source
    else
      _ -> nil
    end
  end

  defp paused_repository(account_id, amp_snapshot_id) do
    Repo.one(
      from(s in Sandbox,
        where: s.account_id == ^account_id and s.amp_paused_snapshot_id == ^amp_snapshot_id,
        where: not is_nil(s.repository),
        order_by: [desc: s.updated_at],
        limit: 1,
        select: s.repository
      )
    )
  end

  # The github.com `owner/name` an Orb's primary checkout tracks, read from
  # its `origin` before it pauses. A guest that answers nothing usable (no
  # checkout yet, another host) leaves the Orb without one. Best effort.
  @origin_read [
    "git",
    "-c",
    "safe.directory=*",
    "-C",
    ClaudeCodeSnapshots.orb_checkout(),
    "config",
    "--get",
    "remote.origin.url"
  ]
  @github_remote ~r{\A(?:https://|ssh://git@|git@)github\.com[/:]([A-Za-z0-9_.-]+)/([A-Za-z0-9_.-]+?)(?:\.git)?/?\z}

  defp orb_repository(%Sandbox{repository: repository}) when is_binary(repository), do: repository

  defp orb_repository(%Sandbox{state: :running, platform: :linux} = sandbox) do
    with {:ok, %{exit_code: 0, stdout: stdout}} <-
           Sandboxes.exec_running(sandbox, @origin_read, cwd: "/", timeout_ms: 5_000),
         [_, owner, name] <- Regex.run(@github_remote, String.trim(stdout)) do
      owner <> "/" <> name
    else
      _ -> nil
    end
  end

  defp orb_repository(_sandbox), do: nil

  defp disk_snapshot(account, attrs, params) do
    case snapshot_id(params) do
      nil ->
        nil

      amp_snapshot_id ->
        default_shape = Sandboxes.default_shape()

        DiskSnapshots.find_ready(
          account.id,
          amp_snapshot_id,
          Map.get(attrs, :template) || Sandboxes.default_template(),
          Map.get(attrs, :workspace_gb) || default_shape.workspace_gb
        )
    end
  end

  defp bootstrap(account, sandbox, params) do
    env =
      Map.merge(
        %{"ORB_TOKEN" => params.orb_token, "AMP_URL" => amp_url(params)},
        tuist_env(account, sandbox)
      )

    # Credentials travel in the exec environment, never in shell source,
    # argv, the database or returned output. Amp's bootstrap is detached; the
    # residency protects it after this short command exits.
    case Sandboxes.exec(sandbox, bootstrap_command(sandbox), env: env, timeout_ms: bootstrap_timeout(sandbox)) do
      {:ok, %{exit_code: 0}} ->
        if is_nil(sandbox.amp_creator_user_id) or is_nil(sandbox.amp_creator_email) do
          _ =
            %{"sandbox_id" => sandbox.id}
            |> CaptureAmpCreatorWorker.new(schedule_in: 5)
            |> Oban.insert()
        end

        {:ok, sandbox}

      failure ->
        # Never log the output: the guest controls it and the env carries the Orb token.
        stage = if Archives.loading_disks?(sandbox), do: " while its restore's disks load", else: ""

        Logger.warning("sandboxes: Orb bootstrap failed#{stage}",
          sandbox_id: sandbox.id,
          node: sandbox.node_name,
          reason: bootstrap_result(failure)
        )

        _ = Sandboxes.release_host_residency(sandbox, "amp:" <> sandbox.amp_orb_id)
        _ = Sandboxes.end_residency(sandbox)
        {:error, :orb_bootstrap_failed}
    end
  end

  # The macOS guest bridge, which the host copies onto each guest's disk, starts
  # Amp in its own session so the exec's process-group fence spares it. The
  # first Orb on a guest installs the Amp CLI, which can take a minute.
  defp bootstrap_command(%Sandbox{platform: :darwin}),
    do: ["/usr/local/libexec/tuist-sandbox/sbx-macos", "--orb-bootstrap"]

  defp bootstrap_command(_sandbox), do: ["/usr/local/bin/sbx-orb-bootstrap"]

  defp bootstrap_result({:ok, %{exit_code: code}}), do: "exit #{inspect(code)}"
  defp bootstrap_result({:error, reason}), do: inspect(reason)

  # A warm restore answers while its disks still stream from the archive, and
  # the guest faults in the Amp CLI from them: on 2026-12-10 a bootstrap right
  # after a 72 s restore took 23.5 s and failed the spawn at 15 s. Amp waits
  # 120 s from the spawn for the bootstrap connection, so the budget stays
  # inside what is left of that after a typical restore.
  defp bootstrap_timeout(%Sandbox{platform: :darwin}), do: 120_000

  defp bootstrap_timeout(sandbox) do
    if Archives.loading_disks?(sandbox), do: 40_000, else: 15_000
  end

  # The guest gets no Tuist credential. The Tuist clients in it sign in by
  # exchanging the Orb's Amp identity token, which works only for an Amp
  # workspace an account connected (`Tuist.Accounts.AmpWorkspaceConnections`),
  # so what an agent can do in Tuist is the account's explicit choice.
  defp tuist_env(account, sandbox), do: Sandboxes.tuist_env(account, sandbox)
end
