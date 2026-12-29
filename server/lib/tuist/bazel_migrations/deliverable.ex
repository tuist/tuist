defmodule Tuist.BazelMigrations.Deliverable do
  @moduledoc """
  The agent's migration as Tuist accepts it: Bazel build files only, as
  `path => content`, checked here on the server because nothing that comes
  out of the agent's sandbox can be trusted.

  Validation later runs these files in a second, fresh sandbox, where the
  only agent-written code that executes is Bazel actions inside Bazel's Linux
  sandbox (read-only home, no network, no inherited environment). So the
  files may not run code outside it: no repository rules, module extensions,
  `use_repo_rule`, module overrides or `patch_cmds`; no `local`,
  `no-sandbox` or `requires-network` actions; no startup, sandbox, strategy,
  remote, registry or import lines in `.bazelrc`, and the same for the
  `bazel_args` in `any2bazel.json`, which validation passes to Bazel; and a
  plain version in `.bazelversion`, since Bazelisk downloads forks named
  there.
  Code from Bazel Central Registry modules is the only code that runs outside
  the sandbox.
  """

  @build_files ~r{\A((.*/)?(BUILD|BUILD\.bazel)|.*\.bzl|MODULE\.bazel|\.bazelrc|\.bazelversion|\.bazelignore|any2bazel\.json)\z}
  @max_files 500
  @max_bytes 2_000_000

  @starlark_forbidden ~r/\b(repository_rule|module_extension|use_repo_rule|archive_override|git_override|local_path_override|single_version_override|multiple_version_override|patch_cmds)\s*[(=]|\blocal\s*=\s*(True|1)\b|["'](local|no-sandbox|no_sandbox|requires-network|no-remote-exec)["']/
  @bazelrc_forbidden ~r/(\A|\s)--(no)?(remote_\w+|bes_\w+|credential_helper\w*|registry|override_repository|override_module|spawn_strategy|strategy|genrule_strategy|dynamic_\w+|sandbox_\w+|experimental_\w*sandbox\w*|experimental_\w*remote\w*|disk_cache|repository_cache|distdir|run_under|bazelrc|enable_workspace|google_\w+|tls_\w+)(=|\s|\z)/
  @jwt ~r/eyJ[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}\.[A-Za-z0-9_-]{8,}/

  def build_file?(path) when is_binary(path) do
    Regex.match?(@build_files, path) and not String.contains?(path, ["..", "//", "\\"]) and
      not String.starts_with?(path, [".git/", ".github/", "/"])
  end

  @doc """
  Checks the changes the agent's sandbox reported (`changed` maps a path to
  its text content, or `nil` when it isn't a readable regular text file;
  `deleted` lists deleted paths). `secrets` are strings that must not appear
  anywhere, such as the ChatGPT token the agent ran with.

  Returns the accepted files or `{:error, reason, detail}`.
  """
  # credo:disable-for-next-line Credo.Check.Refactor.CyclomaticComplexity
  def check(%{"changed" => changed, "deleted" => deleted}, secrets) when is_map(changed) and is_list(deleted) do
    source_edits = length(deleted) + Enum.count(changed, fn {path, _} -> not build_file?(path) end)

    cond do
      source_edits > 0 ->
        {:error, :source_edits, %{"source_edits" => source_edits}}

      changed == %{} ->
        {:error, :no_changes, %{}}

      map_size(changed) > @max_files ->
        {:error, :too_large, %{}}

      Enum.any?(changed, fn {_, content} -> not (is_binary(content) and String.valid?(content)) end) ->
        {:error, :unreadable, %{}}

      changed |> Map.values() |> Enum.map(&byte_size/1) |> Enum.sum() > @max_bytes ->
        {:error, :too_large, %{}}

      leaks?(changed, secrets) ->
        {:error, :credential, %{}}

      path = Enum.find_value(changed, fn {path, content} -> if unsafe?(path, content), do: path end) ->
        {:error, :unsafe, %{"file" => path}}

      true ->
        {:ok, changed}
    end
  end

  def check(_, _), do: {:error, :unreadable, %{}}

  def encode(files), do: JSON.encode!(files)
  def decode(binary), do: JSON.decode!(binary)

  defp leaks?(files, secrets) do
    secrets = Enum.filter(secrets, &(is_binary(&1) and byte_size(&1) >= 16))
    Enum.any?(files, fn {_, content} -> Regex.match?(@jwt, content) or String.contains?(content, secrets) end)
  end

  defp unsafe?(".bazelversion", content), do: not Regex.match?(~r/\A\d+\.\d+\.\d+(rc\d+)?\s*\z/, content)

  defp unsafe?(".bazelrc", content) do
    content
    |> String.split("\n")
    |> Enum.map(&(&1 |> String.split("#", parts: 2) |> hd() |> String.trim()))
    |> Enum.any?(fn line ->
      String.starts_with?(line, ["startup", "import", "try-import"]) or Regex.match?(@bazelrc_forbidden, line)
    end)
  end

  defp unsafe?("any2bazel.json", content) do
    case JSON.decode(content) do
      {:ok, %{} = config} ->
        args = Map.get(config, "bazel_args", [])

        not (is_list(args) and
               Enum.all?(
                 args,
                 &(is_binary(&1) and not Regex.match?(@bazelrc_forbidden, &1))
               ))

      _ ->
        true
    end
  end

  defp unsafe?(path, content) do
    if String.ends_with?(path, [".json", ".bazelignore"]), do: false, else: Regex.match?(@starlark_forbidden, content)
  end
end
