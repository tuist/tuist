defmodule Tuist.Tests.Coverage.Scope do
  @moduledoc """
  The part of a repository a project's coverage and coverage-based test
  selection act on, from the `paths` its client sends: repository-relative
  globs (`*`, `**`, `?`, `[...]`, as `Tuist.Tests.Coverage.ExcludedPaths`
  translates them), where a pattern starting with `!` excludes. Excludes win,
  and a scope with no include covers everything it doesn't exclude. No
  patterns means the whole repository.

  A run's coverage and evidence outside its scope are never stored, so every
  figure and test map leaves them out without filtering at read. Selection
  drops the changed files outside the request's scope before the tracked-file
  check and the rules, so they neither select a test nor make a run fall back.
  """
  alias Tuist.Tests.Coverage.ExcludedPaths

  defstruct include: nil, exclude: nil

  @doc "The scope of `patterns`, or nil for the whole repository."
  def new(patterns) do
    {excludes, includes} =
      (patterns || [])
      |> Enum.filter(&is_binary/1)
      |> Enum.map(&String.trim/1)
      |> Enum.reject(&(&1 in ["", "!"]))
      |> Enum.split_with(&String.starts_with?(&1, "!"))

    excludes = Enum.map(excludes, &String.trim_leading(&1, "!"))

    if includes == [] and excludes == [] do
      nil
    else
      %__MODULE__{
        include: includes |> ExcludedPaths.pattern() |> ExcludedPaths.compile(),
        exclude: excludes |> ExcludedPaths.pattern() |> ExcludedPaths.compile()
      }
    end
  end

  @doc "Whether `path` is in the scope."
  def in_scope?(nil, _path), do: true

  def in_scope?(%__MODULE__{include: include, exclude: exclude}, path) do
    not ExcludedPaths.excluded?(exclude, path) and (is_nil(include) or Regex.match?(include, path))
  end

  @doc "The entries of `files` whose `path` (`:path` or `\"path\"`) is in the scope."
  def filter(nil, files), do: files
  def filter(scope, files), do: Enum.filter(files, &in_scope?(scope, path(&1)))

  @doc "The patterns a request or coverage block sent, deduplicated."
  def patterns(nil), do: []
  def patterns(paths) when is_list(paths), do: paths |> Enum.filter(&is_binary/1) |> Enum.uniq()

  defp path(%{path: path}), do: path
  defp path(%{"path" => path}), do: path
end
