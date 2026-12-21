defmodule Tuist.ReleaseIndex.Bazel do
  @moduledoc false

  alias Tuist.ReleaseIndex

  @registry "https://github.com/bazelbuild/bazel-central-registry.git"
  @metadata ":(glob)modules/*/metadata.json"

  def fetch do
    mirror = Path.join(System.tmp_dir!(), "tuist-bazel-central-registry.git")
    changes(@registry, mirror, ReleaseIndex.snapshot("bazel"))
  end

  # The local ref only helps Git negotiate incremental fetches. Another replica
  # may have published since our last fetch, or a previous publish may have failed.
  @doc false
  def changes(registry, mirror, cursor) do
    with :ok <- File.mkdir_p(mirror),
         {:ok, _} <- git(mirror, ["init", "--bare", "--quiet"]),
         {:ok, _} <- git(mirror, ["fetch", "--quiet", "--no-tags", registry, "+HEAD:refs/heads/registry"]),
         {:ok, sha} <- git(mirror, ["rev-parse", "refs/heads/registry"]) do
      read_changes(mirror, cursor, String.trim(sha))
    end
  end

  defp read_changes(_, head, head), do: :unchanged

  defp read_changes(mirror, cursor, head) do
    with {:ok, paths, deleted} <- metadata_paths(mirror, cursor, head),
         {:ok, dates} <- landing_dates(mirror, head, paths),
         {:ok, rows} <- releases(mirror, head, paths, dates) do
      {:ok, rows ++ deleted, head}
    end
  end

  defp metadata_paths(_, nil, _), do: {:ok, [@metadata], []}

  defp metadata_paths(mirror, cursor, head) do
    with {:ok, diff} <- git(mirror, ["diff", "--no-renames", "--name-status", cursor, head, "--", @metadata]) do
      lines = String.split(diff, "\n", trim: true)
      paths = for <<status, ?\t, path::binary>> <- lines, status != ?D, do: path
      deleted = for "D\t" <> path <- lines, do: {module_name(path), %{}}
      {:ok, paths, deleted}
    end
  end

  defp landing_dates(_, _, []), do: {:ok, %{}}

  # Follow mainline commits, not the author's branch. Walk back before the
  # cursor too: an unyanked release must retain its original landing date.
  defp landing_dates(mirror, head, paths) do
    dirs = if paths == [@metadata], do: ["modules/"], else: Enum.map(paths, &Path.dirname/1)

    args = [
      "log",
      "--first-parent",
      "--reverse",
      "--no-renames",
      "--diff-filter=A",
      "--format=@%ct",
      "--name-only",
      head,
      "--"
    ]

    with {:ok, log} <- git(mirror, args ++ dirs) do
      {_, dates} = log |> String.split("\n", trim: true) |> Enum.reduce({nil, %{}}, &record_date/2)
      {:ok, dates}
    end
  end

  defp record_date("modules/" <> path, {date, dates}) do
    case String.split(path, "/") do
      [name, version, file] when file in ["MODULE.bazel", "source.json"] ->
        {date, Map.put_new(dates, {name, version}, date)}

      _ ->
        {date, dates}
    end
  end

  defp record_date("@" <> timestamp, {_, dates}), do: {String.to_integer(timestamp), dates}
  defp record_date(_, acc), do: acc

  defp releases(_, _, [], _), do: {:ok, []}

  defp releases(mirror, head, paths, dates) do
    with {:ok, tar} <- git(mirror, ["archive", "--format=tar", head | paths]),
         {:ok, files} <- :erl_tar.extract({:binary, tar}, [:memory]) do
      Enum.reduce_while(files, {:ok, []}, &read_metadata(&1, &2, dates))
    end
  end

  defp read_metadata({path, contents}, {:ok, rows}, dates) do
    name = module_name(to_string(path))

    with {:ok, %{"versions" => versions} = metadata} when is_list(versions) <- JSON.decode(contents),
         yanked when is_map(yanked) <- Map.get(metadata, "yanked_versions", %{}) do
      releases =
        for version <- versions,
            not Map.has_key?(yanked, version),
            date = dates[{name, version}],
            into: %{},
            do: {version, date}

      {:cont, {:ok, [{name, releases} | rows]}}
    else
      _ -> {:halt, {:error, {:invalid_metadata, name}}}
    end
  end

  defp module_name(path), do: path |> Path.dirname() |> Path.basename()

  defp git(mirror, [command | _] = args) do
    case System.cmd("timeout", ["-k", "10s", "300s", "git" | args], cd: mirror, env: [{"GIT_TERMINAL_PROMPT", "0"}]) do
      {output, 0} -> {:ok, output}
      {_, status} -> {:error, {:git, command, status}}
    end
  rescue
    error in ErlangError -> {:error, error}
  end
end
