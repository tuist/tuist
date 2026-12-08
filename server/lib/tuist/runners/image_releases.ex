defmodule Tuist.Runners.ImageReleases do
  @moduledoc """
  Starts the rollout of a macOS runner image release
  (`ImageRollouts.start_rollout/3`) when the release workflow reports it
  (`POST /api/internal/runners/image-releases`).

  Only `runner-image-release.yml` on `tuist/tuist`'s main branch may start
  one, proven by a GitHub Actions OIDC token minted for
  `tuist-runner-image-release` by a job of the server's own GitHub
  environment (`server-k8s-<env>`), so a token meant for canary cannot
  start production's rollout. The workflow names each line it moves with
  the pools it reads from the cluster: the line's candidate pool, the image
  the line runs now and the release's image, both pinned by digest.

  Reporting a release again, as a re-run workflow does, returns its rollout
  instead of restarting it, whatever state it reached (superseded included),
  as long as it names
  the same lines and images. A release whose images changed (a rebuild
  moved a tag) supersedes it, as a new Kura tag supersedes the last.
  """
  import Ecto.Query

  alias Tuist.Environment
  alias Tuist.OIDC
  alias Tuist.Repo
  alias Tuist.Runners.ImageRollout
  alias Tuist.Runners.ImageRollouts
  alias Tuist.Runners.LineImages

  require Logger

  @audience "tuist-runner-image-release"
  @repository "tuist/tuist"
  @workflow_ref "tuist/tuist/.github/workflows/runner-image-release.yml@refs/heads/main"
  @probes_workflow_ref "tuist/tuist/.github/workflows/runner-image-line-probes.yml@refs/heads/main"
  @actor "runner-image-release"
  @max_lines 50

  def audience, do: @audience

  @doc "The rollout's lines, for the workflow to see which candidates are open."
  def lines(%ImageRollout{} = rollout), do: ImageRollouts.lines(rollout)

  @doc """
  `{:ok, rollout, :created | :existing}`, `{:error, :unauthorized}`,
  `{:error, :invalid, reason}` for a payload it cannot start a rollout from,
  or `{:error, :unavailable, reason}` when the cluster refused to pin the
  lines' images.
  """
  def report(token, params) do
    with {:ok, claims} <- verify(token, @workflow_ref),
         {:ok, release, lines, mode} <- parse(params) do
      Logger.info("[Runners.ImageReleases] #{release} reported by run #{claims["run_id"]}")
      ensure_rollout(release, lines, mode)
    end
  end

  @doc """
  Records the line probes' results on the release's rollout, as
  `runner-image-line-probes.yml` on main reports them from the server's own
  environment: `{:ok, recorded}`, `{:error, :unauthorized}`, or
  `{:error, :invalid, reason}`.
  """
  def report_probes(token, params) do
    with {:ok, _claims} <- verify(token, @probes_workflow_ref),
         {:ok, release, results} <- parse_probes(params),
         {:ok, rollout} <- active_release_rollout(release) do
      Enum.reduce_while(results, {:ok, 0}, fn {line, result, url}, {:ok, recorded} ->
        case ImageRollouts.record_probe(rollout, line, result, url) do
          {:ok, _line} -> {:cont, {:ok, recorded + 1}}
          {:error, :unknown_line} -> {:halt, {:error, :invalid, "#{line} is not a line of #{release}"}}
          {:error, {:not_active, status}} -> {:halt, {:error, :invalid, "#{release} is #{status}"}}
        end
      end)
    end
  end

  defp parse_probes(%{"release" => release, "results" => [_ | _] = results})
       when is_binary(release) and length(results) <= @max_lines do
    results
    |> Enum.reduce_while({:ok, []}, fn
      %{"line" => line, "result" => result} = entry, {:ok, acc}
      when is_binary(line) and result in ["passed", "failed"] ->
        url = if is_binary(entry["url"]), do: entry["url"]
        {:cont, {:ok, [{line, String.to_existing_atom(result), url} | acc]}}

      _entry, _acc ->
        {:halt, {:error, :invalid, "each result needs a line and passed or failed"}}
    end)
    |> case do
      {:ok, results} -> {:ok, release, Enum.reverse(results)}
      error -> error
    end
  end

  defp parse_probes(_params), do: {:error, :invalid, "expected a release and 1 to #{@max_lines} results"}

  defp active_release_rollout(release) do
    case latest_rollout(release) do
      %ImageRollout{status: status} = rollout when status in [:running, :paused] -> {:ok, rollout}
      %ImageRollout{status: status} -> {:error, :invalid, "#{release} is #{status}"}
      nil -> {:error, :invalid, "no rollout of #{release}"}
    end
  end

  defp verify(token, workflow_ref) when is_binary(token) do
    environment = "server-k8s-" <> Environment.deploy_env_name()

    case OIDC.github_actions_claims(token, @audience) do
      {:ok,
       %{
         "repository" => @repository,
         "job_workflow_ref" => ^workflow_ref,
         "ref" => "refs/heads/main",
         "environment" => ^environment
       } = claims} ->
        {:ok, claims}

      {:ok, claims} ->
        Logger.warning(
          "[Runners.ImageReleases] rejected a token from #{claims["job_workflow_ref"]} (#{claims["environment"]})"
        )

        {:error, :unauthorized}

      {:error, _reason} ->
        {:error, :unauthorized}
    end
  end

  defp verify(_token, _workflow_ref), do: {:error, :unauthorized}

  defp parse(%{"release" => release, "lines" => [_ | _] = lines} = params)
       when is_binary(release) and length(lines) <= @max_lines do
    with {:ok, lines} <- parse_lines(lines),
         :ok <- unique_lines(lines) do
      mode = if params["skip_staging"] == true, do: :expedited
      {:ok, release, lines, mode}
    end
  end

  defp parse(_params), do: {:error, :invalid, "expected a release and 1 to #{@max_lines} lines"}

  defp parse_lines(lines) do
    lines
    |> Enum.reduce_while({:ok, []}, fn
      %{"line" => line, "candidate_pool" => pool, "target_image" => target} = entry, {:ok, acc}
      when is_binary(line) and line != "" and is_binary(pool) and is_binary(target) ->
        if String.ends_with?(pool, "-candidate") do
          baseline = if is_binary(entry["baseline_image"]), do: entry["baseline_image"]
          {:cont, {:ok, [%{line: line, candidate_pool: pool, baseline_image: baseline, target_image: target} | acc]}}
        else
          {:halt, {:error, :invalid, "#{line}: #{pool} is not a candidate pool"}}
        end

      _entry, _acc ->
        {:halt, {:error, :invalid, "each line needs line, candidate_pool and target_image"}}
    end)
    |> case do
      {:ok, lines} -> {:ok, Enum.reverse(lines)}
      error -> error
    end
  end

  defp unique_lines(lines) do
    if lines |> Enum.uniq_by(& &1.line) |> length() == length(lines),
      do: :ok,
      else: {:error, :invalid, "a line is listed twice"}
  end

  defp ensure_rollout(release, lines, mode) do
    case latest_rollout(release) do
      %ImageRollout{} = rollout ->
        if same_targets?(rollout, lines), do: {:ok, rollout, :existing}, else: start(release, lines, mode)

      nil ->
        start(release, lines, mode)
    end
  end

  # The lines are pinned to the images they run before the rollout exists:
  # the deploy that follows resolves the release's tags, and would otherwise
  # move every pool at once. A pin the cluster refuses fails the report, and
  # the workflow's retry pins again.
  defp start(release, lines, mode) do
    opts = [actor: @actor] ++ if(mode, do: [mode: mode], else: [])
    baselines = for %{line: line, baseline_image: image} <- lines, is_binary(image), into: %{}, do: {line, image}

    with :ok <- pin(baselines) do
      case ImageRollouts.start_rollout(release, lines, opts) do
        # A release that skips staging does not wait for the hosts.
        {:ok, rollout} when mode == :expedited ->
          Enum.each(lines, &ImageRollouts.record_staged(rollout, &1.line))
          {:ok, rollout, :created}

        {:ok, rollout} ->
          {:ok, rollout, :created}

        {:error, %Ecto.Changeset{} = changeset} ->
          {:error, :invalid, changeset_message(changeset)}
      end
    end
  end

  defp pin(baselines) do
    case LineImages.pin(baselines) do
      :ok -> :ok
      {:error, {:invalid_line, line}} -> {:error, :invalid, "#{line} is not <xcode or bundle>.<stacked|standalone>"}
      {:error, reason} -> {:error, :unavailable, inspect(reason)}
    end
  end

  defp latest_rollout(release) do
    ImageRollout
    # Superseded ones too: re-running an older release's workflow must not
    # supersede the newer release's rollout.
    |> where([r], r.release == ^release)
    |> order_by([r], desc: r.inserted_at, desc: r.id)
    |> limit(1)
    |> Repo.one()
  end

  defp same_targets?(rollout, lines) do
    existing = rollout |> ImageRollouts.lines() |> MapSet.new(&{&1.line, &1.target_image})
    MapSet.equal?(existing, MapSet.new(lines, &{&1.line, &1.target_image}))
  end

  defp changeset_message(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, _opts} -> message end)
    |> Enum.map_join("; ", fn {field, messages} -> "#{field} #{Enum.join(messages, ", ")}" end)
  end
end
