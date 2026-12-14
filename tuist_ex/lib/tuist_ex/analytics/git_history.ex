defmodule TuistEx.Analytics.GitHistory do
  @moduledoc false

  # A run's Git history, collected from the checkout within the limits the
  # server sets: the fields the run reports (merge base, whether the checkout
  # was dirty), and, once the run exists, the commits the server's graph
  # lacks, the branch heads, and, with coverage, the commit's file listing
  # when the checkout is clean. Both halves are best effort: a run is never
  # lost to a history problem, and what could not be collected is reported
  # with the run so the server can complete it from the VCS provider. Mirrors
  # the command line tool's `GitHistoryService`.

  alias TuistEx.Analytics.Env
  alias TuistEx.Analytics.HTTP
  alias TuistEx.Git
  alias TuistEx.HTTP, as: Client

  @listing_batch_size 10_000
  @missing_batch_size 5_000

  @default_settings %{
    window_days: 365,
    window_commits: 5000,
    deepen_budget_seconds: 60,
    upload_batch_size: 500,
    commit_file_limit: 50_000
  }

  @falsy ["0", "false", "FALSE", "no", "NO"]

  @doc """
  Whether a run collects its history: on CI, where it places runs on the
  default branch's history, and with coverage. `TUIST_GIT_UPLOAD_ENABLED=false`
  turns it off.
  """
  def enabled?(coverage?, environment \\ &System.get_env/1) do
    environment.("TUIST_GIT_UPLOAD_ENABLED") not in @falsy and
      (coverage? or Env.ci?(environment))
  end

  @doc """
  Collects the history of the checkout at `dir`. Returns the collected state
  for `payload/1`, `publish/2` and `upload_listing/2`. Only coverage needs the
  merge base, so only `coverage?` fetches history, and only it uploads the
  commit's file listing, which coverage measures against; any other run reads
  the checkout and asks the remote for the base branch's latest commit at
  most. `TUIST_GIT_UNSHALLOW_ENABLED=false` keeps every run to the checkout.
  """
  def collect(dir, options, environment \\ &System.get_env/1, coverage? \\ false) do
    observed_at = DateTime.utc_now()
    head = Env.git_commit_sha(environment)
    base_branch = Env.base_branch(environment)
    pull_request_number = Env.pull_request_number(environment)

    base = %{
      dir: dir,
      branch: Env.git_branch(environment),
      repository_url: Env.git_remote_url_origin(environment),
      base_branch: base_branch,
      pull_request_number: pull_request_number,
      pull_request?: not is_nil(pull_request_number),
      observed_at: observed_at,
      coverage?: coverage?,
      settings: @default_settings,
      dirty?: false,
      settings_fetched?: false,
      history: nil,
      remote_access: :none
    }

    cond do
      is_nil(head) ->
        Map.put(base, :fallback_reason, "the run's commit is unknown")

      not Git.repository?(dir) ->
        Map.put(base, :fallback_reason, "the working directory is not a Git repository")

      true ->
        {settings, fetched?} = settings(options)
        base = %{base | settings_fetched?: fetched?}
        dirty? = Git.dirty?(dir)

        limits =
          settings
          |> Map.take([:window_days, :window_commits, :deepen_budget_seconds])
          |> Map.put(:remote_access, remote_access(coverage?, environment))

        case Git.history(dir, head, base_branch, limits) do
          {:ok, history} ->
            history = connected(history, base, limits, options, environment)

            %{
              base
              | settings: settings,
                dirty?: dirty?,
                history: history,
                remote_access: ci_access(limits, environment)
            }
            |> Map.put(:fallback_reason, history.fallback_reason)

          {:error, reason} ->
            %{base | settings: settings, dirty?: dirty?} |> Map.put(:fallback_reason, reason)
        end
    end
  end

  # A shallow clone's history with the commits between it and the server's
  # fetched, through the base branch on a pull request and the run's own branch
  # on a push. A server that cannot be asked counts as having them, and nothing
  # is fetched. Only on CI, where runs race each other and the clone is thrown
  # away: the fetch makes it a partial clone.
  defp connected(history, collected, limits, options, environment) do
    if Env.ci?(environment) and collected.repository_url not in [nil, ""] do
      Git.connected_history(
        collected.dir,
        history,
        collected.base_branch || collected.branch,
        limits,
        &unknown_commits(&1, collected.repository_url, options)
      )
    else
      history
    end
  end

  defp unknown_commits(shas, repository_url, options) do
    case missing(shas, "/tests/git-history/commits/missing", repository_url, options) do
      {:ok, missing} -> MapSet.to_list(missing)
      {:error, _reason} -> []
    end
  end

  @doc "The fields the run reports about its history."
  def payload(%{history: nil} = collected) do
    %{
      base_branch: collected.base_branch,
      is_pull_request: collected.pull_request?,
      pull_request_number: collected.pull_request_number,
      history_source: "none",
      history_fallback_reason: collected.fallback_reason,
      git_dirty: collected.dirty?
    }
    |> reject_nil()
  end

  def payload(%{history: history} = collected) do
    %{
      base_branch: history.base_branch,
      merge_base_sha: history.merge_base_sha,
      is_pull_request: collected.pull_request?,
      pull_request_number: collected.pull_request_number,
      git_object_format: history.object_format,
      history_source: "client",
      history_fallback_reason: history.fallback_reason,
      git_dirty: collected.dirty?
    }
    |> reject_nil()
  end

  @doc """
  Sends the commits the server lacks, oldest first so their generation
  numbers are exact, in batches of the server's size, with the branch head
  the run was on and the base branch's. It goes before the runs that
  reference them: the server reads which commits the default branch reached
  when it ingests a run. A checkout without a remote has no graph to upload
  to. Returns the problems it ran into, which are never raised.
  """
  def publish(%{history: nil}, _options), do: []
  def publish(%{repository_url: url}, _options) when url in [nil, ""], do: []

  def publish(collected, options) do
    List.wrap(upload_step("the run's Git history", fn -> upload_commits(collected, options) end))
  end

  @doc """
  With coverage, sends the commit's files when the server lacks them
  (`upload_files/5`, dirty checkout or not), or, to a server without that,
  the listing of a clean checkout. Returns the problems it ran into, which
  are never raised.
  """
  def upload_listing(%{coverage?: false}, _options), do: []
  def upload_listing(%{history: nil}, _options), do: []
  def upload_listing(%{repository_url: url}, _options) when url in [nil, ""], do: []

  # Coverage-based selection stored them before the run.
  def upload_listing(%{history: %{head_sha: sha}, files_stored: sha}, _options), do: []

  def upload_listing(collected, options) do
    List.wrap(
      upload_step("the commit's file listing", fn -> send_listing(collected, options) end)
    )
  end

  @doc """
  `publish/2` and, with coverage, the commit's files in the same requests:
  one `…/git-history/missing` asks which commits and whether the commit's
  files the server lacks, the files go to the URL it signs (`upload_files/5`'s
  format), and `…/git-history` stores the commits, the branch heads and the
  files together. Without coverage, for files selection already stored
  (`:files_stored`), or against a server without the combined endpoints, it
  is `publish/2`, and `upload_listing/2` sends the files after the run.
  Returns `{problems, files_stored}`: the problems it ran into, never raised,
  and the commit whose files the server now has, or nil.
  """
  def sync(%{history: nil} = collected, _options), do: {[], Map.get(collected, :files_stored)}

  def sync(%{repository_url: url} = collected, _options) when url in [nil, ""],
    do: {[], Map.get(collected, :files_stored)}

  # The combined requests are sized by the server's settings: without them
  # nothing is sent, and the next run sends it all.
  def sync(%{coverage?: true, settings_fetched?: false} = collected, _options),
    do:
      {["the Git history settings could not be read: nothing was uploaded"],
       Map.get(collected, :files_stored)}

  def sync(%{coverage?: true, history: %{head_sha: sha}} = collected, options) do
    if Map.get(collected, :files_stored) == sha do
      {publish(collected, options), sha}
    else
      case sync_with_files(collected, options) do
        :unsupported -> {publish(collected, options), nil}
        {:ok, stored} -> {[], stored}
        {:error, problems, stored} -> {problems, stored}
      end
    end
  end

  def sync(collected, options),
    do: {publish(collected, options), Map.get(collected, :files_stored)}

  defp sync_with_files(%{history: history} = collected, options) do
    head = history.head_sha
    shas = Enum.map(history.commits, & &1.sha)

    parents =
      case Enum.find(history.commits, &(&1.sha == head)) do
        %{parents: parents} -> parents
        nil -> []
      end

    first = %{files_sha: head, parent_shas: parents}

    case missing_history(shas, first, collected.repository_url, options) do
      {:error, {:http, 404, _body}} ->
        :unsupported

      {:error, reason} ->
        {:error, ["the run's Git history could not be uploaded: #{inspect(reason)}"], nil}

      {:ok, missing_commits, missing_files, pending} ->
        {files, file_problem} =
          if head in pending, do: {:pending, nil}, else: prepare_files(collected, missing_files)

        case post_commits(collected, missing_commits, files, "/tests/git-history", :all, options) do
          {:ok, response} ->
            stored_files(collected, files, response, file_problem, options)

          {:error, reason} ->
            {:error, ["the run's Git history could not be uploaded: #{inspect(reason)}"], nil}
        end
    end
  end

  # One request: the history holds at most the server's `window_commits`,
  # which is what the endpoint takes.
  # The combined requests' JSON, raw-DEFLATE compressed: SHAs halve, keys
  # repeat.
  defp deflated(options), do: Keyword.put(options, :deflate, true)

  defp missing_history(shas, first, repository_url, options) do
    body = Map.merge(%{repository_url: repository_url, shas: shas}, first)

    case HTTP.project_request(:post, "/tests/git-history/missing", body, deflated(options)) do
      {:ok, %{"missing_commits" => missing, "missing_files" => missing_files} = response}
      when is_list(missing) and is_list(missing_files) ->
        {:ok, MapSet.new(missing), missing_files, response["pending_files"] || []}

      {:ok, other} ->
        {:error, {:unexpected_response, other}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # The commit's files, uploaded to the URL the server signed, as the
  # `files` of the request that stores the commits: nil when the server has
  # them (`:known`) or they couldn't be uploaded, with the problem.
  defp prepare_files(_collected, []), do: {:known, nil}

  defp prepare_files(%{history: history} = collected, [
         %{"storage_key" => key, "upload_url" => url} = missing | _
       ]) do
    with {:ok, %{base: base, output: output}} <-
           Git.files_upload(
             collected.dir,
             history.head_sha,
             missing["bases"] || [],
             files_limits(collected)
           ),
         {:ok, _etag} <- Client.put_binary(url, deflate(output)) do
      {Map.reject(
         %{sha: history.head_sha, storage_key: key, base_sha: base},
         &is_nil(elem(&1, 1))
       ), nil}
    else
      error -> {nil, "the commit's files could not be uploaded: #{inspect(error)}"}
    end
  end

  defp prepare_files(_collected, other), do: {nil, "unexpected missing files: #{inspect(other)}"}

  defp stored_files(%{history: history}, :known, _response, _problem, _options),
    do: {:ok, history.head_sha}

  # An earlier upload's write is still queued: the server has them, but a
  # selection can't diff them yet.
  defp stored_files(_collected, :pending, _response, _problem, _options), do: {:ok, nil}

  defp stored_files(_collected, nil, _response, problem, _options), do: {:error, [problem], nil}

  defp stored_files(%{history: history} = collected, %{} = files, response, _problem, options) do
    sha = history.head_sha

    case response do
      %{"files_status" => "written"} ->
        {:ok, sha}

      # A job finishes the write: the server won't ask for the files again,
      # but a selection can't diff them yet.
      %{"files_status" => "queued"} ->
        {:ok, nil}

      # The base's files expired meanwhile: the tree, as `upload_files/5`
      # sends it.
      %{"files_status" => "rejected"} when is_map_key(files, :base_sha) ->
        case upload_files(
               collected.dir,
               sha,
               collected.repository_url,
               options,
               [limits: files_limits(collected)],
               false
             ) do
          status when status in [:written, :known] -> {:ok, sha}
          :queued -> {:ok, nil}
          other -> {:error, ["the commit's files could not be uploaded: #{inspect(other)}"], nil}
        end

      other ->
        {:error, ["the commit's files could not be uploaded: #{inspect(other)}"], nil}
    end
  end

  defp files_limits(collected) do
    %{
      remote_access: Map.get(collected, :remote_access, :none),
      deepen_budget_seconds: collected.settings.deepen_budget_seconds
    }
  end

  defp upload_step(what, fun) do
    case fun.() do
      :ok -> nil
      {:error, reason} -> "#{what} could not be uploaded: #{inspect(reason)}"
    end
  end

  defp upload_commits(%{history: history} = collected, options) do
    shas = Enum.map(history.commits, & &1.sha)

    with {:ok, missing} <-
           missing(shas, "/tests/git-history/commits/missing", collected.repository_url, options),
         {:ok, _response} <-
           post_commits(
             collected,
             missing,
             nil,
             "/tests/git-history/commits",
             collected.settings.upload_batch_size,
             options
           ) do
      :ok
    end
  end

  # The missing commits in batches of `batch_size` (`:all` for one request),
  # the branch heads and `files` (unless nil or `:known`) on the last.
  # Returns the last response.
  defp post_commits(%{history: history} = collected, missing, files, suffix, batch_size, options) do
    files = if is_map(files), do: files
    # `git log` lists children before their parents, so reversed, a stable
    # sort keeps parents first among commits made in the same second.
    to_upload =
      history.commits
      |> Enum.reverse()
      |> Enum.filter(&MapSet.member?(missing, &1.sha))
      |> Enum.sort_by(&DateTime.to_unix(&1.committed_at))
      |> Enum.map(fn commit ->
        %{
          sha: commit.sha,
          parents: commit.parents,
          committed_at: DateTime.to_iso8601(commit.committed_at)
        }
      end)

    branch_heads =
      Enum.map(branch_heads(collected), fn {branch, sha} ->
        %{branch: branch, sha: sha, observed_at: DateTime.to_iso8601(collected.observed_at)}
      end)

    batches =
      case to_upload do
        [] -> if branch_heads == [] and is_nil(files), do: [], else: [[]]
        _ when batch_size == :all -> [to_upload]
        _ -> Enum.chunk_every(to_upload, max(batch_size, 1))
      end

    last = length(batches) - 1

    batches
    |> Enum.with_index()
    |> Enum.reduce_while({:ok, %{}}, fn {batch, index}, _acc ->
      body =
        %{
          repository_url: collected.repository_url,
          object_format: history.object_format,
          commits: batch,
          branch_heads: if(index == last, do: branch_heads, else: [])
        }
        |> then(&if(index == last and files, do: Map.put(&1, :files, files), else: &1))

      # The combined endpoint is served only by servers that inflate request
      # bodies; the old one keeps plain JSON.
      options = if suffix == "/tests/git-history", do: deflated(options), else: options

      case HTTP.project_request(:post, suffix, body, options) do
        {:ok, response} -> {:cont, {:ok, if(is_map(response), do: response, else: %{})}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  # A pull request's run is how the default branch's head is seen between the
  # default branch's own runs. The checkout may not have that commit: the run
  # that tested it, a merge queue's typically, sent it already.
  defp branch_heads(%{branch: branch, history: history}) do
    base_head =
      if history.base_branch && history.base_branch != branch && history.base_head_sha,
        do: [{history.base_branch, history.base_head_sha}],
        else: []

    if(branch, do: [{branch, history.head_sha}], else: []) ++ base_head
  end

  # A server that takes a commit's files as a diff from one it knows is sent
  # that, once per commit, dirty checkout or not: it's the commit's tree,
  # not the working tree. An older one gets the listing as before.
  defp send_listing(%{history: history} = collected, options) do
    limits = %{
      remote_access: Map.get(collected, :remote_access, :none),
      deepen_budget_seconds: collected.settings.deepen_budget_seconds
    }

    case upload_files(collected.dir, history.head_sha, collected.repository_url, options,
           limits: limits
         ) do
      :unsupported -> send_whole_listing(collected, options)
      status when status in [:written, :queued, :known] -> :ok
      {:error, reason} -> {:error, reason}
      other -> {:error, other}
    end
  end

  @doc """
  Sends the files of the commit `sha` of the checkout at `dir` when the
  server lacks them: Git's raw diff from the commit the server offers that
  changes the fewest files (`Git.files_upload/4`), or the whole tree, raw
  DEFLATE compressed through the URL the server signs, then
  `…/git-history/files` to store it. A diff the server finds no longer
  applies is sent again as the tree. Returns `:known` when the server
  already has them, `:written` once it stored them, `:queued` when it
  finishes later, `:unsupported` against a server without the endpoints, or
  `{:error, reason}`. Options: `:parent_shas` (for a commit the server's
  graph lacks), `:limits` (`Git.files_upload/4`'s) and `:request` (stands
  in for `HTTP.project_request/4`).
  """
  def upload_files(dir, sha, repository_url, options, opts \\ []) do
    upload_files(dir, sha, repository_url, options, opts, true)
  end

  defp upload_files(dir, sha, repository_url, options, opts, diff?) do
    body = %{
      repository_url: repository_url,
      shas: [sha],
      parent_shas: Keyword.get(opts, :parent_shas, [])
    }

    request = Keyword.get(opts, :request, &HTTP.project_request/4)

    case request.(:post, "/tests/git-history/files/missing", body, options) do
      # Uploaded already, but the server is still writing them: nothing to
      # send, and nothing to rely on yet.
      {:ok, %{"missing" => []} = response} ->
        if sha in (response["pending"] || []), do: :queued, else: :known

      {:ok, %{"missing" => [%{"storage_key" => key, "upload_url" => url} = missing | _]}} ->
        bases = if diff?, do: missing["bases"] || [], else: []

        with {:ok, %{base: base, output: output}} <-
               Git.files_upload(dir, sha, bases, Keyword.get(opts, :limits, %{})),
             {:ok, _etag} <- Client.put_binary(url, deflate(output)),
             {:ok, %{"status" => status}} <-
               request.(
                 :post,
                 "/tests/git-history/files",
                 %{repository_url: repository_url, sha: sha, storage_key: key, base_sha: base}
                 |> Map.reject(fn {_key, value} -> is_nil(value) end),
                 options
               ) do
          case status do
            "rejected" when not is_nil(base) ->
              upload_files(dir, sha, repository_url, options, opts, false)

            "written" ->
              :written

            "queued" ->
              :queued

            other ->
              {:error, {:upload_status, other}}
          end
        end

      {:error, {:http, 404, _body}} ->
        :unsupported

      {:ok, other} ->
        {:error, {:unexpected_response, other}}

      {:error, reason} ->
        {:error, reason}
    end
  end

  # Raw DEFLATE, what the server inflates.
  defp deflate(data) do
    z = :zlib.open()
    :ok = :zlib.deflateInit(z, :default, :deflated, -15, 8, :default)

    try do
      IO.iodata_to_binary(:zlib.deflate(z, data, :finish))
    after
      :zlib.close(z)
    end
  end

  defp send_whole_listing(%{dirty?: true}, _options), do: :ok

  defp send_whole_listing(%{history: history} = collected, options) do
    with {:ok, missing} <-
           missing(
             [history.head_sha],
             "/tests/git-history/listings/missing",
             collected.repository_url,
             options
           ),
         true <- MapSet.member?(missing, history.head_sha) || :ok,
         {:ok, listing} <-
           Git.commit_files(collected.dir, history.head_sha, collected.settings.commit_file_limit) do
      files = listing.files

      batches =
        case Enum.chunk_every(files, @listing_batch_size) do
          [] -> [[]]
          batches -> batches
        end

      last = length(batches) - 1

      batches
      |> Enum.with_index()
      |> Enum.reduce_while(:ok, fn {batch, index}, :ok ->
        body = %{
          repository_url: collected.repository_url,
          sha: history.head_sha,
          files: batch,
          complete: index == last,
          truncated: listing.truncated,
          files_count: length(files)
        }

        case HTTP.project_request(:post, "/tests/git-history/listings", body, options) do
          {:ok, _} -> {:cont, :ok}
          {:error, reason} -> {:halt, {:error, reason}}
        end
      end)
    else
      :error -> {:error, :listing_unreadable}
      other -> other
    end
  end

  defp missing(shas, suffix, repository_url, options) do
    shas
    |> Enum.chunk_every(@missing_batch_size)
    |> Enum.reduce_while({:ok, MapSet.new()}, fn batch, {:ok, acc} ->
      case HTTP.project_request(
             :post,
             suffix,
             %{repository_url: repository_url, shas: batch},
             options
           ) do
        {:ok, %{"missing" => missing}} -> {:cont, {:ok, MapSet.union(acc, MapSet.new(missing))}}
        {:ok, other} -> {:halt, {:error, {:unexpected_response, other}}}
        {:error, reason} -> {:halt, {:error, reason}}
      end
    end)
  end

  defp settings(options) do
    case HTTP.project_request(:get, "/tests/git-history/settings", nil, options) do
      {:ok, body} when is_map(body) ->
        settings =
          Map.new(@default_settings, fn {key, default} ->
            case Map.get(body, Atom.to_string(key)) do
              value when is_integer(value) -> {key, value}
              _ -> {key, default}
            end
          end)

        {settings, true}

      _ ->
        {@default_settings, false}
    end
  end

  # Fetching a base's trees turns the clone into a partial one, which only a
  # CI checkout, thrown away after the job, may become.
  defp ci_access(%{remote_access: :history}, environment),
    do: if(Env.ci?(environment), do: :history, else: :none)

  defp ci_access(_limits, _environment), do: :none

  defp remote_access(coverage?, environment) do
    cond do
      environment.("TUIST_GIT_UNSHALLOW_ENABLED") in @falsy -> :none
      coverage? -> :history
      true -> :base_head
    end
  end

  defp reject_nil(map), do: Map.reject(map, fn {_key, value} -> is_nil(value) end)
end
