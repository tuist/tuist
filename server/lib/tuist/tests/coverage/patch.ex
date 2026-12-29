defmodule Tuist.Tests.Coverage.Patch do
  @moduledoc """
  A pull request's **patch coverage**: how many of the executable lines its
  diff adds or modifies the commit's runs covered, as Codecov, Coveralls and
  SonarQube report coverage on changed lines. A line that isn't executable
  code (a comment, a blank line, a declaration) is left out, and so is a
  removed line, which no longer exists to cover.

  The diff runs from the pull request's base (the merge base the comparison
  starts from, `Tuist.Tests.Coverage.Comparison`) to the commit the runs
  measured, a pull request's merge checkout included: its diff from the base
  is the pull request's change applied to the base, and its line numbers are
  the ones the runs counted.

  What the commit's runs executed is read from their rows in ClickHouse, only
  for the changed paths. On a commit whose skipped tests were all carried
  forward, the lines carried into a changed file count too, as they do in the
  commit's total: a skipped test carries when every file it executed has the
  same contents at the commit (`Tuist.Tests.Coverage.Reported`), which holds
  for a file an earlier push of the pull request changed and this one didn't.
  An incomplete commit's carried lines aren't stored, so its patch counts
  only what ran at the commit.

  Tuist stores which paths a commit changed (`Tuist.GitHistory.changed_files/4`)
  but not the files' contents, so the changed line numbers come from the
  repository's host (the caller's `diff` function, GitHub's compare). The
  stored paths decide first whether any changed file holds measured code: a
  pull request that changes none (documentation, configuration) needs no
  request to the host.
  """
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.GitHistory
  alias Tuist.Projects
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.Coverage.Evidence
  alias Tuist.Tests.Coverage.Reported

  # Paths per ClickHouse read: one array parameter each, well under its
  # 128 KiB cap.
  @paths_chunk 1_000

  @doc """
  The patch coverage of `head` (a `Commits.summary/2` row) from `base_sha`,
  or nil when the diff can't be read. `diff` takes the base and head SHAs
  and returns `{:ok, %{files: [%{path:, added_lines:}], truncated:}}`, where
  `added_lines` are the head's line numbers the diff adds or modifies, or an
  error.

  Returns `covered_lines`, `executable_lines`, `coverage` (nil without
  executable changed lines), `files` (each changed file with executable
  changed lines: `path`, its `covered_lines`, `executable_lines`, `coverage`,
  `missing_lines` as `[first, last]` ranges and the `targets` that compile
  it, most missed first), `targets` (each module with executable changed
  lines: `name`, `covered_lines`, `executable_lines` and `coverage`, least
  covered first) and `truncated` (the host listed only part of the diff).
  """
  def compute(project_id, head, base_sha, diff) do
    sha = head.git_commit_sha
    excluded = Coverage.excluded(project_id, [])
    # The runs the head's totals count, as its summary lists them.
    run_ids =
      case Map.get(head, :test_run_ids) do
        [_ | _] = ids -> ids
        _ -> Commits.run_ids(project_id, sha)
      end

    carried = Map.get(head, :reported_kind) == "reported"

    case stored_paths(head, base_sha) do
      [] ->
        result([], false)

      paths when is_list(paths) and not carried ->
        lines = head_lines(project_id, run_ids, paths, excluded)
        if map_size(lines) == 0, do: result([], false), else: from_diff(diff, base_sha, sha, fn _paths -> lines end)

      _paths ->
        from_diff(diff, base_sha, sha, fn paths ->
          lines = head_lines(project_id, run_ids, paths, excluded)
          if carried, do: with_carried(lines, Projects.get_project_by_id(project_id), sha, paths, excluded), else: lines
        end)
    end
  end

  # The changed files' lines as the commit's file pages read them
  # (`Commits.file_detail/4`): with the lines carried into them, and for a
  # file no run at the commit compiled, from the runs it was carried from.
  defp with_carried(lines, project, sha, paths, excluded) do
    carried = Reported.files_at(project, sha, paths)

    unbuilt =
      carried
      |> Map.drop(Map.keys(lines))
      |> Enum.group_by(fn {_path, file} -> file.source_run_ids end, &elem(&1, 0))
      |> Enum.flat_map(fn {run_ids, paths} -> head_lines(project.id, run_ids, paths, excluded) end)
      |> Map.new(fn {path, {executable, covered, targets}} ->
        reached = carried_into(carried, path, executable)

        # What the basis kept whole counts with the lines it covered, and so
        # does a file read from an earlier push, whose own tests may have
        # covered other lines than those carried.
        reached =
          if carried[path].from_earlier or
               (carried[path].from_basis and MapSet.size(reached) < MapSet.size(covered)),
             do: MapSet.union(reached, covered),
             else: reached

        {path, {executable, reached, targets}}
      end)

    lines
    |> Map.new(fn {path, {executable, covered, targets}} ->
      {path, {executable, MapSet.union(covered, carried_into(carried, path, executable)), targets}}
    end)
    |> Map.merge(unbuilt)
  end

  defp carried_into(carried, path, executable) do
    carried
    |> Map.get(path, %{carried_lines: []})
    |> Map.fetch!(:carried_lines)
    |> MapSet.new()
    |> MapSet.intersection(executable)
  end

  # `lines` reads the head's lines for the diff's paths.
  defp from_diff(diff, base_sha, sha, lines) do
    case diff.(base_sha, sha) do
      {:ok, %{files: files, truncated: truncated}} ->
        lines = lines.(Enum.map(files, & &1.path))
        files |> Enum.map(&file(&1, lines)) |> Enum.reject(&is_nil/1) |> result(truncated)

      _ ->
        nil
    end
  end

  # The paths the head has that differ from the base, by the stored file
  # changes, or `:unknown` while either commit's aren't written.
  defp stored_paths(%{git_repository_id: repository_id}, _base_sha) when repository_id in [nil, 0], do: :unknown

  defp stored_paths(head, base_sha) do
    case GitHistory.changed_files(head.git_repository_id, base_sha, head.git_commit_sha) do
      :unknown -> :unknown
      files -> for %{to: to, path: path} <- files, not is_nil(to), do: path
    end
  end

  # The executable and covered lines the runs hold for each of `paths`,
  # merged across runs and shards (a line is covered when any covered it),
  # keyed by path. Files without line data, test code and excluded paths are
  # left out.
  defp head_lines(_project_id, [], _paths, _excluded), do: %{}
  defp head_lines(_project_id, _run_ids, [], _excluded), do: %{}

  defp head_lines(project_id, run_ids, paths, excluded) do
    for path_chunk <- Enum.chunk_every(Enum.uniq(paths), @paths_chunk),
        run_chunk <- Coverage.id_chunks(run_ids, div(900, 2)),
        row <- read_lines(project_id, run_chunk, path_chunk, excluded),
        reduce: %{} do
      acc ->
        new = {MapSet.new(row.executable), MapSet.new(row.covered), MapSet.new(row.targets)}

        Map.update(acc, row.path, new, fn {executable, covered, targets} ->
          {MapSet.union(executable, MapSet.new(row.executable)), MapSet.union(covered, MapSet.new(row.covered)),
           MapSet.union(targets, MapSet.new(row.targets))}
        end)
    end
  end

  defp read_lines(project_id, run_ids, paths, excluded) do
    ClickHouseRepo.all(
      from(f in Coverage.without_excluded(Coverage.report_files_for_runs(project_id, run_ids), excluded),
        where: f.path in ^paths and not f.is_test and fragment("length(?) > 0", f.line_numbers),
        group_by: f.path,
        select: %{
          path: f.path,
          executable: fragment("groupUniqArrayArray(?)", f.line_numbers),
          covered:
            fragment("groupUniqArrayArray(arrayFilter((l, c) -> c > 0, ?, ?))", f.line_numbers, f.execution_counts),
          targets: fragment("groupUniqArrayArray(?)", f.targets)
        }
      )
    )
  end

  defp file(%{path: path, added_lines: added}, lines) do
    with {executable, covered, targets} <- Map.get(lines, path),
         [_ | _] = changed <- Enum.filter(added, &MapSet.member?(executable, &1)) do
      {hit, missed} = Enum.split_with(changed, &MapSet.member?(covered, &1))

      %{
        path: path,
        covered_lines: length(hit),
        executable_lines: length(changed),
        coverage: Coverage.percentage(length(hit), length(changed)),
        missing_lines: Evidence.line_ranges(missed),
        targets: targets |> MapSet.to_list() |> Enum.sort()
      }
    else
      _ -> nil
    end
  end

  defp result(files, truncated) do
    covered = files |> Enum.map(& &1.covered_lines) |> Enum.sum()
    executable = files |> Enum.map(& &1.executable_lines) |> Enum.sum()

    %{
      covered_lines: covered,
      executable_lines: executable,
      coverage: if(executable > 0, do: Coverage.percentage(covered, executable)),
      files: Enum.sort_by(files, &{-(&1.executable_lines - &1.covered_lines), &1.coverage, &1.path}),
      targets: targets(files),
      truncated: truncated
    }
  end

  # Each module's share of the changed lines: the files the module compiles,
  # a file in several modules counting in each, as the module totals count
  # it (`Commits.targets_of/1`).
  defp targets(files) do
    files
    |> Enum.flat_map(fn file -> Enum.map(file.targets, &{&1, file}) end)
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map(fn {name, files} ->
      covered = files |> Enum.map(& &1.covered_lines) |> Enum.sum()
      executable = files |> Enum.map(& &1.executable_lines) |> Enum.sum()

      %{
        name: name,
        covered_lines: covered,
        executable_lines: executable,
        coverage: Coverage.percentage(covered, executable)
      }
    end)
    |> Enum.sort_by(&{&1.coverage, &1.name})
  end

  @doc """
  The head's line numbers a unified diff's hunks (GitHub's `patch` of one
  file) add or modify: the `+` lines, numbered from each hunk's `+start`.
  """
  def added_lines(nil), do: []

  def added_lines(patch) do
    patch
    |> String.split("\n")
    |> Enum.reduce({nil, []}, fn
      "@@" <> _ = header, {_line, added} ->
        case Regex.run(~r/^@@ -\d+(?:,\d+)? \+(\d+)(?:,\d+)? @@/, header) do
          [_, start] -> {String.to_integer(start), added}
          _ -> {nil, added}
        end

      _text, {nil, added} ->
        {nil, added}

      "+" <> _, {line, added} ->
        {line + 1, [line | added]}

      "-" <> _, {line, added} ->
        {line, added}

      "\\" <> _, {line, added} ->
        {line, added}

      _context, {line, added} ->
        {line + 1, added}
    end)
    |> elem(1)
    |> Enum.reverse()
  end
end
