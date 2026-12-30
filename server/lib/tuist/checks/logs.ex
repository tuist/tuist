defmodule Tuist.Checks.Logs do
  @moduledoc """
  What each target of a check job printed, from the same stream of events as
  `Tuist.Checks.Targets`.

  Struo redacts the secrets a target declares before it sends its output. A
  target can still print the job's own Tuist token, or a secret of the account
  that it didn't declare, so this masks both. A job whose secrets can't be read
  to mask them, or changed since it received them, stores no logs.
  """

  import Ecto.Query

  alias Once.Events.V1.LogChunk, as: LogEvent
  alias Once.Events.V1.LogScope
  alias Once.Events.V1.RunEvent
  alias Tuist.Checks
  alias Tuist.Checks.Job
  alias Tuist.Checks.LogChunk
  alias Tuist.Checks.Target
  alias Tuist.ClickHouseRepo
  alias Tuist.Repo
  alias Tuist.Secrets

  # The start of a target's output is kept, as the job's log on its runner has
  # all of it.
  @max_target_bytes 16 * 1024 * 1024
  # What all of a job's targets can store. A pull request says which targets it
  # has, so without this it could fill the table.
  @max_job_bytes 256 * 1024 * 1024
  # The end of a target's output is shown.
  @max_read_bytes 1024 * 1024
  @max_lines 1_000
  @max_line_length 10_000
  @flush_interval_ms 1_000

  # An account token, `tuist_<id>_<secret>`.
  @token ~r/tuist_[0-9a-fA-F-]{36}_[^\s"'&]+/
  @token_prefix_bytes byte_size("tuist_") + 36 + byte_size("_")
  # Moves the cursor or clears the screen, unlike a color (`m`).
  @terminal_control ~r/\e\[[0-9;?]*[A-Za-ln-z]/

  def max_target_bytes, do: @max_target_bytes

  @doc "How long a chunk can wait in memory before a read finds it."
  def flush_interval_ms, do: @flush_interval_ms

  @doc """
  Stores what a batch of a Struo run's events says targets printed, and tells
  open pages. The job must already have the targets, so this comes after
  `Tuist.Checks.Targets.ingest/2`.
  """
  def ingest(nil, _struo_run_id, _events), do: :ok

  def ingest(%{job_id: job_id} = reporter, struo_run_id, events) do
    chunks = events |> Enum.flat_map(&chunk/1) |> mask_received(job_id)
    open = if chunks == [], do: MapSet.new(), else: count(job_id, chunks)
    now = DateTime.utc_now()

    chunks
    |> Enum.filter(&(&1.target_id in open))
    |> Enum.map(fn chunk ->
      reporter
      |> Map.take([:job_id, :account_id, :token_id])
      |> Map.merge(%{struo_run_id: struo_run_id, inserted_at: now})
      |> Map.merge(chunk)
    end)
    |> LogChunk.Buffer.insert_all()

    if chunks != [], do: Checks.broadcast_targets(reporter)
    :ok
  end

  @doc """
  The end of a target's output as numbered lines, only those that contain
  `search` if given. `total` counts every line and `matches` the ones found.
  `truncated?` says the search didn't see the start of a long output, and
  `stored?` is false once the output has expired.
  """
  def read(%Target{} = target, search \\ "") do
    {secrets, {chunks, lines_before}} =
      case received(target.job_id) do
        {:ok, secrets} -> {secrets, chunks(target)}
        {:error, _reason} -> {[], {[], 0}}
      end

    truncated? = lines_before > 0
    lines = lines(if(truncated?, do: without_partial_lines(chunks), else: chunks), secrets)
    # The first line shown would start halfway.
    lines = if truncated?, do: Enum.drop(lines, 1), else: without_headings(lines, target.target_id)
    numbered = Enum.with_index(lines, if(truncated?, do: lines_before + 2, else: 1))

    found =
      if search == "" do
        numbered
      else
        search = String.downcase(search)
        Enum.filter(numbered, fn {line, _number} -> line |> plain() |> String.downcase() |> String.contains?(search) end)
      end

    %{
      lines: found |> Enum.take(-@max_lines) |> Enum.map(fn {text, number} -> %{number: number, text: text} end),
      matches: length(found),
      total: length(lines) + if(truncated?, do: lines_before + 1, else: 0),
      truncated?: truncated?,
      stored?: chunks != []
    }
  end

  @doc "A line without its colors."
  def plain(line), do: String.replace(line, ~r/\e\[[0-9;]*m/, "")

  defp chunk(
         %RunEvent{payload: {:log_chunk, %LogEvent{scope: %LogScope{scope: {:target_execution_id, id}}} = event}} = run
       ) do
    if event.bytes == "",
      do: [],
      else: [
        %{
          target_id: id,
          seq: run.seq,
          epoch_ms: run.epoch_ms,
          stream: if(event.stream in [:STREAM_STDERR, 2], do: 2, else: 1),
          bytes: mask_secret(event.bytes)
        }
      ]
  end

  defp chunk(_event), do: []

  # A secret that two chunks split is only found again when they are read.
  defp mask_received([], _job_id), do: []

  defp mask_received(chunks, job_id) do
    case current(job_id) do
      {:ok, secrets} -> Enum.map(chunks, &%{&1 | bytes: mask_values(&1.bytes, secrets)})
      {:error, _reason} -> []
    end
  end

  # The job still prints the value it received, which only the log of a runner
  # job knows once somebody has changed it.
  defp current(job_id) do
    if Secrets.changed_since_delivery?(Repo.get!(Job, job_id).workflow_job_id),
      do: {:error, :secrets_changed},
      else: received(job_id)
  end

  defp mask_values(bytes, []), do: bytes
  defp mask_values(bytes, secrets), do: String.replace(bytes, secrets, "***")

  # The lines of the secrets the job received, as the runner masks its own log.
  # Shorter ones would mask ordinary text.
  defp received(job_id) do
    job = Job |> Repo.get!(job_id) |> Repo.preload(run: :account)

    with {:ok, values} <- Secrets.delivered_values(job.run.account, job.workflow_job_id) do
      {:ok,
       values
       |> Enum.flat_map(&String.split(&1, "\n"))
       |> Enum.map(&String.trim/1)
       |> Enum.filter(&(byte_size(&1) >= 3))}
    end
  end

  # Counts the output of the targets the job has, and returns the ones that
  # still have room. A chunk that is sent again counts twice, so a target can
  # only be cut off early, never late.
  defp count(job_id, chunks) do
    sizes =
      chunks
      |> Enum.group_by(& &1.target_id, &byte_size(&1.bytes))
      |> Enum.filter(fn {id, _sizes} -> String.valid?(id) and not String.contains?(id, <<0>>) end)
      |> Enum.sort()
      |> Enum.map(fn {id, sizes} -> %{target_id: id, bytes: Enum.sum(sizes)} end)

    if sizes == [] do
      MapSet.new()
    else
      {_count, targets} =
        Repo.update_all(
          from(t in Target,
            join: s in values(sizes, %{target_id: :string, bytes: :integer}),
            on: s.target_id == t.target_id,
            where: t.job_id == ^job_id,
            update: [set: [log_bytes: t.log_bytes + s.bytes]],
            select: {t.target_id, t.log_bytes - s.bytes}
          ),
          []
        )

      stored = Repo.one(from(t in Target, where: t.job_id == ^job_id, select: type(sum(t.log_bytes), :integer)))

      if stored > @max_job_bytes,
        do: MapSet.new(),
        else: for({id, before} <- targets, before < @max_target_bytes, into: MapSet.new(), do: id)
    end
  end

  defp chunks(%Target{job_id: job_id, target_id: target_id}) do
    # A runner that is lost can leave the start of a log behind.
    claim = Repo.one(from(j in Job, where: j.id == ^job_id and not is_nil(j.token_id), select: j.token_id))
    if claim, do: chunks(job_id, claim, target_id), else: {[], 0}
  end

  defp chunks(job_id, token_id, target_id) do
    stored =
      from(c in LogChunk,
        where: c.job_id == ^job_id and c.token_id == ^token_id and c.target_id == ^target_id,
        group_by: [c.epoch_ms, c.struo_run_id, c.seq],
        select: %{
          epoch_ms: c.epoch_ms,
          struo_run_id: c.struo_run_id,
          seq: c.seq,
          stream: fragment("any(?)", c.stream),
          bytes: fragment("any(?)", c.bytes)
        }
      )

    # With how much was printed from each chunk to the end.
    sized =
      from(c in subquery(stored),
        windows: [newest: [order_by: [desc: c.epoch_ms, desc: c.struo_run_id, desc: c.seq]]],
        select: %{
          epoch_ms: c.epoch_ms,
          struo_run_id: c.struo_run_id,
          seq: c.seq,
          stream: c.stream,
          bytes: c.bytes,
          to_end: over(sum(fragment("length(?)", c.bytes)), :newest)
        }
      )

    chunks =
      ClickHouseRepo.all(
        from(c in subquery(sized),
          where: c.to_end <= @max_read_bytes,
          order_by: [asc: c.epoch_ms, asc: c.struo_run_id, asc: c.seq],
          select: %{stream: c.stream, bytes: c.bytes}
        )
      )

    lines_before =
      ClickHouseRepo.one(
        from(c in subquery(sized),
          where: c.to_end > @max_read_bytes,
          select: fragment("sum(countSubstrings(?, '\\n'))", c.bytes)
        )
      )

    {chunks, lines_before || 0}
  end

  # stdout and stderr can each stop halfway a line, so a line ends in the
  # stream it started in.
  defp lines(chunks, secrets) do
    {lines, unfinished} =
      Enum.flat_map_reduce(chunks, %{}, fn %{stream: stream, bytes: bytes}, unfinished ->
        {rest, lines} = List.pop_at(String.split(Map.get(unfinished, stream, "") <> bytes, "\n"), -1)
        {lines, Map.put(unfinished, stream, rest)}
      end)

    Enum.map(lines ++ for({_stream, rest} <- unfinished, rest != "", do: rest), &clean(&1, secrets))
  end

  # Struo prints a blank line and `$ <target> (<action>)` before each action,
  # also when its result comes from the cache. That only helps to tell the
  # output of several actions apart.
  defp without_headings(lines, target_id) do
    heading? = &(String.starts_with?(&1, "$ #{target_id} (") and String.ends_with?(&1, ")"))

    # Both the sections and their lines are in reverse.
    sections =
      Enum.reduce(lines, [[]], fn line, [section | sections] ->
        cond do
          not heading?.(line) -> [[line | section] | sections]
          match?(["" | _], section) -> [[line], tl(section) | sections]
          true -> [[line], section | sections]
        end
      end)

    case Enum.reject(sections, fn section -> section == [] or (match?([_], section) and heading?.(hd(section))) end) do
      [section] -> section |> Enum.reverse() |> Enum.drop_while(heading?)
      sections -> sections |> Enum.reverse() |> Enum.flat_map(&Enum.reverse/1)
    end
  end

  # As a terminal would show it: a progress bar writes its line again after
  # each carriage return.
  defp clean(line, secrets) do
    line
    |> String.replace_invalid()
    |> String.trim_trailing("\r")
    |> String.split("\r")
    |> List.last()
    |> String.replace(@terminal_control, "")
    |> mask()
    |> mask_values(secrets)
    |> String.slice(0, @max_line_length)
  end

  # A chunk can end halfway a token. Its start stays recognizable, so that
  # `mask/1` still finds the token once the rest of it follows.
  defp mask_secret(bytes), do: String.replace(bytes, @token, &(binary_part(&1, 0, @token_prefix_bytes) <> "***"))

  defp mask(line), do: String.replace(line, @token, "***")

  # The first line of each stream can start halfway, even inside a token.
  defp without_partial_lines(chunks) do
    chunks
    |> Enum.map_reduce(MapSet.new(), fn %{stream: stream, bytes: bytes} = chunk, whole ->
      with false <- stream in whole, [_partial, rest] <- String.split(bytes, "\n", parts: 2) do
        {%{chunk | bytes: "\n" <> rest}, MapSet.put(whole, stream)}
      else
        true -> {chunk, whole}
        [_partial] -> {%{chunk | bytes: ""}, whole}
      end
    end)
    |> elem(0)
  end
end
