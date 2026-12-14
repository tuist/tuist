defmodule Tuist.Runners.ImageRollouts do
  @moduledoc """
  Wave-based rollouts of runner image releases, macOS and Linux, modelled on
  `Tuist.Kura.Rollouts` and advanced every minute by
  `Tuist.Runners.Workers.ImageRolloutsWorker`.

  A rollout moves one `runner-image@<release>` across this environment's
  catalog lines, or one `linux-runner-image@<release>` across its Linux
  shapes (`ImageRolloutLine`), and each platform has its own. Each line's
  hosts first stage the target image (Linux hosts did so before the release
  was reported), then its probe runs on the line's candidate pool. A Linux
  candidate keeps no runner warm and starts Pods only while its line has no
  queued job, and for routed customer jobs only while the line has no idle
  runner either (`Tuist.Runners.scaling_signals_for_fleet/1`).
  The waves then move routing, not pool images: a wave that starts sends
  its accounts' jobs to every line's candidate pool, and only the rollout
  completing promotes the lines, moving their own pools to the target.

  Waves are frozen at creation, as Kura's are. Wave 0 holds the accounts
  on `runner_image_candidate_rollout` (Tuist's own); waves 1..3 split the
  remaining accounts with jobs on the rollout's platform 5% / 25% / rest by
  recent jobs ascending.
  Wave 0 starts once every line is staged and soaks 15 minutes; each later
  wave soaks 5. The soak clock runs only while the gate holds and resets
  on any blip; a wave that cannot soak within its deadline pauses the
  rollout.

  The gate compares each line's candidate against its control: the routed
  accounts' jobs on the line's own runners over the week before staging and
  since (`ImageCandidates.outcomes/2`). A line regresses when its candidate
  failed at least three jobs and an exact binomial test at the control's
  rate puts that many failures under 1% likely. A line with fewer than
  three candidate jobs or 30 control jobs passes on its soak alone unless
  its candidate already failed three, and its `line_promoted` event says so
  (`gate: soak_only`).

  `:expedited` rollouts (everything outside production, and any rollout an
  operator expedites) skip the waves and promote once every line is staged.
  """
  import Ecto.Query

  alias Tuist.Environment
  alias Tuist.Repo
  alias Tuist.Runners.ImageCandidates
  alias Tuist.Runners.ImageRollout
  alias Tuist.Runners.ImageRolloutEvent
  alias Tuist.Runners.ImageRolloutLine
  alias Tuist.Runners.ImageRolloutWaveAssignment
  alias Tuist.Runners.ImageStaging
  alias Tuist.Runners.LineImages
  alias Tuist.Runners.WorkflowJob

  require Logger

  @flag :runner_image_candidate_rollout
  @platforms [:macos, :linux]

  @wave_one_fraction 0.05
  @wave_two_fraction 0.25
  @last_wave 3

  @canary_soak_seconds 15 * 60
  @wave_soak_seconds 5 * 60
  @wave_deadline_seconds 2 * 60 * 60

  @usage_window_days 7

  # A rollout's candidate runners run a line 2-4 jobs (0.86.3, 0.86.4), so
  # the candidate is tested exactly against the control's rate rather than
  # by a normal approximation; the control reaches back a week.
  @min_failures 3
  @min_control_jobs 30
  @significance 0.01

  @system_actor "system"

  ## Lookups

  @doc "The platform's single non-terminal (running or paused) rollout, or nil."
  def active_rollout(platform \\ :macos) when platform in @platforms do
    ImageRollout
    |> where([r], r.platform == ^platform and r.status in [:running, :paused])
    |> Repo.one()
  end

  def get_rollout(id) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> Repo.get(ImageRollout, uuid)
      :error -> nil
    end
  end

  def lines(%ImageRollout{id: id}) do
    ImageRolloutLine
    |> where([l], l.runner_image_rollout_id == ^id)
    |> order_by([l], asc: l.line)
    |> Repo.all()
  end

  def events(%ImageRollout{id: id}) do
    ImageRolloutEvent
    |> where([e], e.runner_image_rollout_id == ^id)
    |> order_by([e], asc: e.inserted_at, asc: e.id)
    |> Repo.all()
  end

  @doc """
  The wave the account was assigned in the active rollout, or nil when no
  rollout is active or the account has no assignment.
  """
  def wave_for_account(account_id, platform \\ :macos) do
    case active_rollout(platform) do
      nil -> nil
      rollout -> assigned_wave(rollout, account_id)
    end
  end

  @doc """
  Whether runner image rollouts send the account's jobs to `candidate_pool`.
  The newest rollout with a line on that pool decides: `:none` when there is
  none (the caller decides), `false` once it ended (an aborted rollout's
  candidate runs nobody's jobs, and a completed one already promoted the
  line), otherwise whether the account's wave has started and the line is
  not skipped. A paused rollout keeps routing the waves it already
  started, as a paused Kura rollout keeps the servers it already moved.
  One query: dispatch asks only while a line has a candidate pool.
  """
  def candidate_routing(account_id, candidate_pool) when is_binary(candidate_pool) do
    ImageRollout
    |> join(:inner, [r], l in ImageRolloutLine,
      on: l.runner_image_rollout_id == r.id and l.candidate_pool == ^candidate_pool
    )
    |> join(:left, [r], a in ImageRolloutWaveAssignment,
      on: a.runner_image_rollout_id == r.id and a.account_id == ^account_id
    )
    |> order_by([r], desc: r.inserted_at, desc: r.id)
    |> limit(1)
    |> select([r, l, a], {r, l.skipped_reason, a.wave})
    |> Repo.one()
    |> case do
      nil -> :none
      {%ImageRollout{status: status}, _skipped, _wave} when status not in [:running, :paused] -> false
      {_rollout, skipped, _wave} when not is_nil(skipped) -> false
      {_rollout, nil, nil} -> false
      {rollout, nil, wave} -> wave_started?(rollout, wave)
    end
  end

  defp wave_started?(%ImageRollout{current_wave: current, wave_started_at: started_at}, wave) do
    wave < current or (wave == current and not is_nil(started_at))
  end

  defp assigned_wave(%ImageRollout{id: id}, account_id) do
    ImageRolloutWaveAssignment
    |> where([a], a.runner_image_rollout_id == ^id and a.account_id == ^account_id)
    |> select([a], a.wave)
    |> Repo.one()
  end

  ## Creation

  @doc """
  Starts a rollout of `release` over `lines`, each a map with `:line`,
  `:candidate_pool`, `:target_image` and optionally `:baseline_image`.
  Supersedes the platform's active rollout, if any. Options: `:platform`
  (`:macos` by default), `:mode` (defaults to `:progressive` in production
  and `:expedited` elsewhere) and `:actor`.
  """
  def start_rollout(release, lines, opts \\ []) when is_binary(release) and is_list(lines) do
    actor = Keyword.get(opts, :actor, @system_actor)
    mode = Keyword.get_lazy(opts, :mode, &default_mode/0)
    platform = Keyword.get(opts, :platform, :macos)

    Repo.transaction(fn ->
      supersede_active(platform, release, actor)

      with {:ok, rollout} <-
             %{release: release, mode: mode, platform: platform} |> ImageRollout.create_changeset() |> Repo.insert(),
           :ok <- insert_lines(rollout, lines) do
        assignments = if mode == :progressive, do: compute_wave_assignments(platform), else: []
        insert_wave_assignments(rollout, assignments)

        record_event(rollout, "created", actor, nil, %{
          mode: mode,
          lines: Enum.map(lines, & &1.line),
          waves: assignments |> Enum.frequencies_by(&elem(&1, 1)) |> Map.new(fn {k, v} -> {to_string(k), v} end)
        })

        rollout
      else
        {:error, reason} -> Repo.rollback(reason)
      end
    end)
  end

  defp default_mode, do: if(Environment.prod?(), do: :progressive, else: :expedited)

  defp supersede_active(platform, release, actor) do
    ImageRollout
    |> where([r], r.platform == ^platform and r.status in [:running, :paused])
    |> lock("FOR UPDATE")
    |> Repo.all()
    |> Enum.each(fn rollout ->
      rollout = rollout |> ImageRollout.update_changeset(%{status: :superseded}) |> Repo.update!()
      record_event(rollout, "superseded", actor, nil, %{by_release: release})
    end)
  end

  defp insert_lines(rollout, lines) do
    Enum.reduce_while(lines, :ok, fn line, :ok ->
      line
      |> Map.take([:line, :candidate_pool, :baseline_image, :target_image])
      |> Map.put(:runner_image_rollout_id, rollout.id)
      |> ImageRolloutLine.create_changeset()
      |> Repo.insert()
      |> case do
        {:ok, _line} -> {:cont, :ok}
        {:error, changeset} -> {:halt, {:error, changeset}}
      end
    end)
  end

  defp compute_wave_assignments(platform) do
    canary = MapSet.new(flagged_account_ids())
    usage = recent_jobs_by_account(platform)

    rest =
      usage
      |> Map.keys()
      |> Enum.reject(&MapSet.member?(canary, &1))
      |> Enum.sort_by(&{Map.fetch!(usage, &1), &1})

    {wave_one, rest} = Enum.split(rest, fraction_count(length(rest), @wave_one_fraction))
    {wave_two, wave_three} = Enum.split(rest, fraction_count(length(rest), @wave_two_fraction))

    Enum.map(Enum.sort(canary), &{&1, 0}) ++
      Enum.map(wave_one, &{&1, 1}) ++ Enum.map(wave_two, &{&1, 2}) ++ Enum.map(wave_three, &{&1, @last_wave})
  end

  defp fraction_count(0, _fraction), do: 0
  defp fraction_count(count, fraction), do: max(ceil(count * fraction), 1)

  # Accounts the flag names as actors. A globally enabled flag would put
  # every account on the candidates already, so it adds no one here.
  defp flagged_account_ids do
    case FunWithFlags.get_flag(@flag) do
      %FunWithFlags.Flag{gates: gates} ->
        Enum.flat_map(gates, fn
          %FunWithFlags.Gate{type: :actor, for: "account:" <> id, enabled: true} ->
            case Integer.parse(id) do
              {id, ""} -> [id]
              _ -> []
            end

          _gate ->
            []
        end)

      _ ->
        []
    end
  end

  defp recent_jobs_by_account(platform) do
    since = DateTime.add(DateTime.utc_now(), -@usage_window_days * 24 * 60 * 60, :second)
    platform = Atom.to_string(platform)

    WorkflowJob
    |> where([j], j.platform == ^platform and j.enqueued_at >= ^since)
    |> group_by([j], j.account_id)
    |> select([j], {j.account_id, count(j.workflow_job_id)})
    |> Repo.all()
    |> Map.new()
  end

  defp insert_wave_assignments(_rollout, []), do: :ok

  defp insert_wave_assignments(rollout, assignments) do
    timestamp = now()

    assignments
    |> Stream.map(fn {account_id, wave} ->
      %{
        id: Ecto.UUID.generate(),
        runner_image_rollout_id: rollout.id,
        account_id: account_id,
        wave: wave,
        inserted_at: timestamp,
        updated_at: timestamp
      }
    end)
    |> Stream.chunk_every(1_000)
    |> Enum.each(&Repo.insert_all(ImageRolloutWaveAssignment, &1))
  end

  ## Line progress

  @doc "Records that the line's hosts hold its target image."
  def record_staged(%ImageRollout{} = rollout, line) do
    update_line(rollout, line, "line_staged", fn
      %ImageRolloutLine{staged_at: nil} -> {%{staged_at: now()}, %{}}
      _line -> :noop
    end)
  end

  @doc "Records the line probe's result on the candidate pool: `:passed` or `:failed`."
  def record_probe(%ImageRollout{} = rollout, line, result, url \\ nil) when result in [:passed, :failed] do
    update_line(rollout, line, "line_probed", fn _line ->
      {%{probe_status: result, probe_url: url, probed_at: now()}, %{result: result, url: url}}
    end)
  end

  @doc "Takes the line out of the rollout, so it neither holds the waves nor is promoted."
  def skip_line(%ImageRollout{} = rollout, line, reason) when is_binary(reason) do
    update_line(rollout, line, "line_skipped", fn _line -> {%{skipped_reason: reason}, %{reason: reason}} end)
  end

  defp update_line(rollout, line_key, action, fun) do
    with_locked_rollout(rollout.id, fn
      %ImageRollout{status: status} = rollout when status in [:running, :paused] ->
        case Repo.get_by(ImageRolloutLine, runner_image_rollout_id: rollout.id, line: line_key) do
          nil ->
            {:error, :unknown_line}

          line ->
            case fun.(line) do
              :noop ->
                {:ok, line}

              {attrs, metadata} ->
                line = line |> ImageRolloutLine.update_changeset(attrs) |> Repo.update!()
                record_event(rollout, action, @system_actor, nil, Map.put(metadata, :line, line_key))
                {:ok, line}
            end
        end

      rollout ->
        {:error, {:not_active, rollout.status}}
    end)
  end

  ## Advancing

  @doc "Advances each platform's active rollout one tick."
  def sync do
    close_drained_candidates()
    Enum.each(@platforms, &sync_platform/1)
  end

  defp sync_platform(platform) do
    case active_rollout(platform) do
      %ImageRollout{status: :running} = rollout ->
        record_staging(rollout)

        with_locked_rollout(rollout.id, fn
          %ImageRollout{status: :running} = rollout -> advance(rollout, active_lines(rollout))
          _rollout -> :ok
        end)

      _ ->
        :ok
    end
  end

  # Read outside the rollout's lock: each line lists the cluster's Nodes.
  # The hour of staging counts from when the release was reported.
  defp record_staging(rollout) do
    for %ImageRolloutLine{staged_at: nil, skipped_reason: nil} = line <- lines(rollout),
        ImageStaging.staged?(rollout.platform, line, rollout.inserted_at) do
      record_staged(rollout, line.line)
    end
  end

  defp active_lines(rollout), do: rollout |> lines() |> Enum.filter(&is_nil(&1.skipped_reason))

  defp advance(%ImageRollout{mode: :expedited} = rollout, lines) do
    if Enum.all?(lines, &(&1.staged_at != nil)), do: complete_rollout(rollout, lines), else: :ok
  end

  # Wave 0 opens once every line's hosts hold the target and its candidate
  # pool exists; a pool the API refuses is tried again next tick.
  defp advance(%ImageRollout{wave_started_at: nil} = rollout, lines) do
    if Enum.all?(lines, &(&1.staged_at != nil)) and open_candidates(rollout, lines) == :ok,
      do: start_wave(rollout, rollout.current_wave),
      else: :ok
  end

  defp advance(rollout, lines) do
    case gate(lines) do
      {:regressed, details} ->
        pause_rollout(rollout, "regressed", details)

      :healthy ->
        healthy_since = rollout.wave_healthy_since || now()

        rollout =
          if rollout.wave_healthy_since,
            do: rollout,
            else: rollout |> ImageRollout.update_changeset(%{wave_healthy_since: healthy_since}) |> Repo.update!()

        if DateTime.diff(now(), healthy_since, :second) >= soak_seconds(rollout.current_wave) do
          complete_wave(rollout, lines)
        else
          :ok
        end

      {:unhealthy, _details} ->
        rollout =
          if rollout.wave_healthy_since,
            do: rollout |> ImageRollout.update_changeset(%{wave_healthy_since: nil}) |> Repo.update!(),
            else: rollout

        if DateTime.diff(now(), rollout.wave_started_at, :second) >= @wave_deadline_seconds do
          pause_rollout(rollout, "wave_deadline_exceeded", %{wave: rollout.current_wave})
        else
          :ok
        end
    end
  end

  defp soak_seconds(0), do: @canary_soak_seconds
  defp soak_seconds(_wave), do: @wave_soak_seconds

  defp start_wave(rollout, wave) do
    rollout =
      rollout
      |> ImageRollout.update_changeset(%{current_wave: wave, wave_started_at: now(), wave_healthy_since: nil})
      |> Repo.update!()

    record_event(rollout, "wave_started", @system_actor, nil, %{wave: wave})
  end

  defp complete_wave(%ImageRollout{current_wave: @last_wave} = rollout, lines) do
    complete_rollout(rollout, lines)
  end

  defp complete_wave(rollout, _lines) do
    record_event(rollout, "wave_completed", @system_actor, nil, %{wave: rollout.current_wave})
    start_wave(rollout, rollout.current_wave + 1)
  end

  # The rollout completes only once every line's pools moved; a line the
  # API refused keeps it running, and the next tick moves the rest.
  defp complete_rollout(rollout, lines) do
    case promote_lines(rollout, lines) do
      :ok -> mark_completed(rollout, lines)
      {:error, _reason} -> :ok
    end
  end

  defp mark_completed(rollout, lines) do
    timestamp = now()

    if rollout.mode == :progressive,
      do: record_event(rollout, "wave_completed", @system_actor, nil, %{wave: rollout.current_wave})

    rollout =
      rollout
      |> ImageRollout.update_changeset(%{status: :completed, completed_at: timestamp, wave_healthy_since: nil})
      |> Repo.update!()

    record_event(rollout, "completed", @system_actor, nil, %{lines: Enum.map(lines, & &1.line)})
  end

  defp open_candidates(rollout, lines) do
    Enum.reduce_while(lines, :ok, fn
      %ImageRolloutLine{candidate_opened_at: %DateTime{}}, :ok ->
        {:cont, :ok}

      line, :ok ->
        case LineImages.open_candidate(line.candidate_pool, line.target_image) do
          :ok ->
            line |> ImageRolloutLine.update_changeset(%{candidate_opened_at: now()}) |> Repo.update!()
            record_event(rollout, "candidate_opened", @system_actor, nil, %{line: line.line, pool: line.candidate_pool})
            {:cont, :ok}

          {:error, reason} ->
            Logger.warning("[Runners.ImageRollouts] could not open #{line.candidate_pool}: #{inspect(reason)}")
            {:halt, {:error, reason}}
        end
    end)
  end

  # Whether the gate compared the line's jobs or let it through on its soak
  # alone. Expedited rollouts have no gate.
  defp promotion_evidence(%ImageRollout{mode: :expedited}, _line), do: %{}

  defp promotion_evidence(_rollout, line) do
    outcomes = ImageCandidates.outcomes(line.candidate_pool, line.staged_at)
    Map.put(outcomes, :gate, if(comparable?(outcomes), do: "judged", else: "soak_only"))
  end

  defp promote_lines(rollout, lines) do
    Enum.reduce_while(lines, :ok, fn
      %ImageRolloutLine{promoted_at: %DateTime{}}, :ok ->
        {:cont, :ok}

      line, :ok ->
        case LineImages.promote(line.line, line.target_image) do
          :ok ->
            line |> ImageRolloutLine.update_changeset(%{promoted_at: now()}) |> Repo.update!()

            record_event(
              rollout,
              "line_promoted",
              @system_actor,
              nil,
              Map.merge(%{line: line.line, image: line.target_image}, promotion_evidence(rollout, line))
            )

            {:cont, :ok}

          {:error, reason} ->
            Logger.warning("[Runners.ImageRollouts] could not promote #{line.line}: #{inspect(reason)}")
            {:halt, {:error, reason}}
        end
    end)
  end

  @doc """
  Whether `pool` is a candidate pool a rollout opened and has not closed,
  so the line's runners claim its jobs and dispatch may route to it.
  """
  def open_candidate_pool?(pool) when is_binary(pool) do
    open_candidate_lines()
    |> where([l], l.candidate_pool == ^pool)
    |> Repo.exists?()
  end

  defp open_candidate_lines do
    where(ImageRolloutLine, [l], not is_nil(l.candidate_opened_at) and is_nil(l.candidate_closed_at))
  end

  # A candidate pool outlives its rollout until no job is queued on it or
  # running from it: the line's own runners take its queued jobs once routing
  # stops, and deleting the pool earlier would strand them. A newer rollout
  # that reopened the same pool takes it over instead of losing it.
  defp close_drained_candidates do
    open_candidate_lines()
    |> join(:inner, [l], r in ImageRollout, on: r.id == l.runner_image_rollout_id)
    |> where([_l, r], r.status in [:completed, :aborted, :superseded])
    |> Repo.all()
    |> Enum.each(&close_candidate/1)
  end

  defp close_candidate(line) do
    cond do
      reopened?(line) -> mark_closed(line, %{handed_over: true})
      not drained?(line.candidate_pool) -> :ok
      LineImages.close_candidate(line.candidate_pool) == :ok -> mark_closed(line, %{})
      true -> :ok
    end
  end

  defp reopened?(line) do
    open_candidate_lines()
    |> join(:inner, [l], r in ImageRollout, on: r.id == l.runner_image_rollout_id)
    |> where([l, r], l.candidate_pool == ^line.candidate_pool and l.id != ^line.id and r.status in [:running, :paused])
    |> Repo.exists?()
  end

  defp drained?(pool) do
    not (WorkflowJob
         |> where([j], j.fleet_name == ^pool and j.status in ["queued", "claimed", "running"])
         |> Repo.exists?())
  end

  defp mark_closed(line, metadata) do
    line |> ImageRolloutLine.update_changeset(%{candidate_closed_at: now()}) |> Repo.update!()

    record_event(
      %ImageRollout{id: line.runner_image_rollout_id, release: ""},
      "candidate_closed",
      @system_actor,
      nil,
      Map.merge(metadata, %{line: line.line, pool: line.candidate_pool})
    )
  end

  defp pause_rollout(rollout, reason, details) do
    rollout =
      rollout
      |> ImageRollout.update_changeset(%{
        status: :paused,
        paused_at: now(),
        pause_reason: reason,
        wave_healthy_since: nil
      })
      |> Repo.update!()

    record_event(rollout, "paused", @system_actor, reason, Map.put(details, :wave, rollout.current_wave))
  end

  # A regressed line pauses the rollout at once. Any other line that cannot
  # vouch for its image yet (no passing probe, or too few jobs to compare
  # while the candidate already failed several) only stops the soak clock.
  defp gate(lines) do
    verdicts = Enum.map(lines, &{&1, line_verdict(&1)})

    case Enum.find(verdicts, &match?({_line, {:regressed, _}}, &1)) do
      {line, {:regressed, seen}} ->
        {:regressed, Map.put(seen, :line, line.line)}

      nil ->
        case Enum.find(verdicts, &match?({_line, {:unhealthy, _}}, &1)) do
          {line, {:unhealthy, why}} -> {:unhealthy, %{line: line.line, why: why}}
          nil -> :healthy
        end
    end
  end

  defp line_verdict(%ImageRolloutLine{probe_status: :failed}), do: {:unhealthy, :probe_failed}
  defp line_verdict(%ImageRolloutLine{probe_status: :pending}), do: {:unhealthy, :probe_pending}

  defp line_verdict(%ImageRolloutLine{candidate_pool: pool, staged_at: staged_at}) do
    judge(ImageCandidates.outcomes(pool, staged_at))
  end

  @doc false
  # The deploy script's judge(), minus its longest-soak escape: here the
  # wave deadline pauses a line that cannot vouch for itself, and an
  # operator decides.
  def judge(%{candidate: %{jobs: cj, failures: cf} = candidate, control: %{jobs: kj, failures: kf} = control} = outcomes) do
    seen = %{candidate: candidate, control: control}

    cond do
      not comparable?(outcomes) ->
        if cf >= @min_failures, do: {:unhealthy, :too_few_jobs_with_failures}, else: :healthy

      regressed?(cj, cf, kj, kf) ->
        {:regressed, seen}

      true ->
        :healthy
    end
  end

  # Fewer candidate jobs than the failure floor cannot regress.
  defp comparable?(%{candidate: %{jobs: cj}, control: %{jobs: kj}}), do: cj >= @min_failures and kj >= @min_control_jobs

  defp regressed?(cj, cf, kj, kf), do: cf >= @min_failures and binomial_tail(cj, cf, (kf + 1) / (kj + 2)) < @significance

  # P(X >= f) for X ~ Binomial(n, p): one minus the terms below f, each from
  # the one before. The control's rate is smoothed (`(kf + 1) / (kj + 2)`)
  # so a control without failures does not make any failure significant.
  defp binomial_tail(n, f, p) do
    {below, _term} =
      Enum.reduce(0..(f - 1)//1, {0.0, :math.pow(1 - p, n)}, fn k, {sum, term} ->
        {sum + term, term * (n - k) / (k + 1) * p / (1 - p)}
      end)

    1 - below
  end

  ## Operator verbs

  def pause(%ImageRollout{} = rollout, actor, reason) when is_binary(actor) do
    with_locked_rollout(rollout.id, fn
      %ImageRollout{status: :running} = rollout ->
        rollout =
          rollout
          |> ImageRollout.update_changeset(%{
            status: :paused,
            paused_at: now(),
            pause_reason: "manual",
            wave_healthy_since: nil
          })
          |> Repo.update!()

        record_event(rollout, "paused", actor, reason, %{wave: rollout.current_wave, manual: true})
        {:ok, rollout}

      rollout ->
        {:error, {:not_pausable, rollout.status}}
    end)
  end

  @doc """
  Resumes a paused rollout. The wave's clock restarts, so it gets a full
  deadline again. Pass `expected_paused_at:` to resume only the pause the
  caller read.
  """
  def resume(%ImageRollout{} = rollout, actor, reason, opts \\ []) when is_binary(actor) do
    expected_paused_at = Keyword.get(opts, :expected_paused_at)

    with_locked_rollout(rollout.id, fn
      %ImageRollout{status: :paused, paused_at: paused_at}
      when not is_nil(expected_paused_at) and paused_at != expected_paused_at ->
        {:error, :stale_revision}

      %ImageRollout{status: :paused} = rollout ->
        rollout =
          rollout
          |> ImageRollout.update_changeset(%{
            status: :running,
            paused_at: nil,
            pause_reason: nil,
            wave_started_at: rollout.wave_started_at && now(),
            wave_healthy_since: nil
          })
          |> Repo.update!()

        record_event(rollout, "resumed", actor, reason, %{wave: rollout.current_wave})
        {:ok, rollout}

      rollout ->
        {:error, {:not_resumable, rollout.status}}
    end)
  end

  @doc "Skips the remaining waves: the next tick promotes every staged line."
  def expedite(%ImageRollout{} = rollout, actor, reason) when is_binary(actor) do
    with_locked_rollout(rollout.id, fn
      %ImageRollout{status: status} = rollout when status in [:running, :paused] ->
        rollout =
          rollout
          |> ImageRollout.update_changeset(%{
            status: :running,
            mode: :expedited,
            paused_at: nil,
            pause_reason: nil,
            wave_healthy_since: nil
          })
          |> Repo.update!()

        record_event(rollout, "expedited", actor, reason, %{wave: rollout.current_wave})
        {:ok, rollout}

      rollout ->
        {:error, {:not_expeditable, rollout.status}}
    end)
  end

  @doc """
  Terminal stop: no line is promoted and routing returns every account to
  the lines' own pools. Rolling the candidate pools back stays a separate
  step.
  """
  def abort(%ImageRollout{} = rollout, actor, reason) when is_binary(actor) do
    with_locked_rollout(rollout.id, fn
      %ImageRollout{status: status} = rollout when status in [:running, :paused] ->
        rollout = rollout |> ImageRollout.update_changeset(%{status: :aborted}) |> Repo.update!()
        record_event(rollout, "aborted", actor, reason, %{wave: rollout.current_wave})
        {:ok, rollout}

      rollout ->
        {:error, {:not_abortable, rollout.status}}
    end)
  end

  ## Helpers

  defp with_locked_rollout(rollout_id, fun) do
    {:ok, result} =
      Repo.transaction(fn ->
        ImageRollout
        |> where([r], r.id == ^rollout_id)
        |> lock("FOR UPDATE")
        |> Repo.one!()
        |> fun.()
      end)

    result
  end

  defp record_event(rollout, action, actor, reason, metadata) do
    %{
      runner_image_rollout_id: rollout.id,
      action: action,
      actor: actor,
      reason: reason,
      metadata: metadata
    }
    |> ImageRolloutEvent.create_changeset()
    |> Repo.insert!()

    Logger.info("[Runners.ImageRollouts] #{rollout.release} #{action}: #{inspect(metadata)}")
    :ok
  end

  defp now, do: DateTime.truncate(DateTime.utc_now(), :second)
end
