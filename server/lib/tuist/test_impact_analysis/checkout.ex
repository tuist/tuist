defmodule Tuist.TestImpactAnalysis.Checkout do
  @moduledoc """
  What a run's checkout held beyond its commit: the uncommitted files its
  impact run recorded (`dirty_files`, each `%{path, status, blob, head_blob}`,
  `blob` the working tree's, `""` when deleted, and `head_blob` the checked-out
  commit's, `""` when the working tree added the file or the client didn't
  say).

  Evidence and baselines are matched by content, so a dirty run counts like a
  clean one as long as the server knows its working tree:

  - Its confirmations sit at a **checkout key** (`key/3`): its commit, plus a
    digest of the uncommitted files that are tracked files, so a confirmation
    only counts where both the committed and the uncommitted tracked files are
    the baseline's. A dirty run whose uncommitted files are none of the
    tracked files confirms at its plain commit. A file outside the run's
    coverage paths is never a tracked file
    (`Tuist.TestImpactAnalysis.TrackedFiles`), so it leaves the key alone.
  - It can be a baseline. Selection reads a baseline's blobs as its runs'
    measured ones, its working tree's, with the diff from its commit applied,
    so the baseline's uncommitted files are laid over that diff
    (`overlay/2`): a path whose blob is the baseline's working tree's drops
    out, as a lock file a CI job regenerates the same way every time does,
    and any other keeps the checkout's blob.
  """
  alias Tuist.TestImpactAnalysis.TrackedFiles

  @doc "The working-tree state of `files`, `\"\"` for a clean checkout: baselines group their runs by it."
  def state([]), do: ""
  def state(files), do: digest(Enum.map(files, &{&1.path, &1.blob}))

  @doc """
  The key a run's confirmations are written at: `commit_sha` when no
  uncommitted file is a tracked file (`matcher`,
  `Tuist.TestImpactAnalysis.TrackedFiles.matcher/2`), else
  `<commit_sha>~<digest of the tracked ones>`.
  """
  def key(commit_sha, files, matcher) do
    case tracked_digest(files, matcher) do
      "" -> commit_sha
      digest -> "#{commit_sha}~#{digest}"
    end
  end

  @doc "The digest of the uncommitted tracked files, `\"\"` when there are none."
  def tracked_digest(files, matcher) do
    case Enum.filter(files, &tracked?(matcher, &1.path)) do
      [] -> ""
      tracked -> digest(Enum.map(tracked, &{&1.path, &1.blob}))
    end
  end

  @doc "A checkout key's commit and tracked digest (`key/3`)."
  def split(key) do
    case String.split(key, "~", parts: 2) do
      [sha, digest] -> {sha, digest}
      [sha] -> {sha, ""}
    end
  end

  @doc """
  The diff from a baseline whose checkout had `baseline_files` uncommitted,
  given `changed_files`, the diff from the baseline's commit (`%{path,
  status, blob, ...}`). Each of the baseline's uncommitted paths is compared
  with the checkout's blob: the diff's for a path it holds, else the
  baseline commit's (`head_blob`), since a path the diff doesn't hold is the
  baseline commit's in the checkout. Equal, the path drops out; otherwise it
  is a change from the baseline's working tree, with an empty blob when the
  checkout's isn't known, which no evidence matches.
  """
  def overlay(changed_files, []), do: changed_files

  def overlay(changed_files, baseline_files) do
    baseline_files
    |> Enum.reduce(Map.new(changed_files, &{&1.path, &1}), fn file, acc ->
      entry = Map.get(acc, file.path)
      current = checkout_blob(entry, file)

      if current == file.blob do
        Map.delete(acc, file.path)
      else
        status =
          cond do
            file.blob == "" -> "A"
            match?(%{status: "D"}, entry) or (is_nil(entry) and current == "") -> "D"
            true -> "M"
          end

        changed = %{path: file.path, status: status, blob: if(current != "", do: current)}
        Map.put(acc, file.path, Map.merge(entry || %{affected_modules: nil}, changed))
      end
    end)
    |> Map.values()
    |> Enum.sort_by(& &1.path)
  end

  defp checkout_blob(nil, file), do: file.head_blob || ""
  defp checkout_blob(%{status: "D"}, _file), do: ""
  defp checkout_blob(entry, _file), do: entry.blob || ""

  defp tracked?(matcher, path), do: TrackedFiles.tracked?(matcher, path)

  defp digest(pairs) do
    pairs
    |> Enum.sort()
    |> Enum.map_join("\n", fn {path, blob} -> "#{path}\t#{blob}" end)
    |> then(&:crypto.hash(:sha256, &1))
    |> binary_part(0, 8)
    |> Base.encode16(case: :lower)
  end
end
