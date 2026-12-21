defmodule Tuist.BazelMigrations.SetupFiles do
  @moduledoc """
  The Tuist wiring Tuist adds next to the agent's migration in the pull
  request. The agent never writes these.

  CI signs in with GitHub's OIDC token, which Tuist maps to the projects
  connected to the repository, so the workflow carries no secret and reaches
  only this project. `tuist bazel setup` then writes the machine-local
  `.bazelrc.tuist` that the committed `.bazelrc` imports.
  """

  @workflow ".github/workflows/tuist-bazel.yml"

  def files(account_handle, project_handle, base_branch, bazelrc) do
    [
      {"tuist.toml", ~s(project = "#{account_handle}/#{project_handle}"\n)},
      {".bazelrc", with_import(bazelrc)},
      {@workflow, workflow(base_branch)}
    ]
  end

  def workflow_path, do: @workflow

  defp with_import(nil), do: import_line()

  defp with_import(bazelrc) do
    if bazelrc |> String.split("\n") |> Enum.any?(&(String.trim(&1) == "try-import %workspace%/.bazelrc.tuist")),
      do: bazelrc,
      else: String.trim_trailing(bazelrc) <> "\n\n" <> import_line()
  end

  defp import_line, do: "# Written by `tuist bazel setup`; not committed.\ntry-import %workspace%/.bazelrc.tuist\n"

  defp workflow(base_branch) do
    """
    name: Bazel (Tuist)

    on:
      pull_request:
      push:
        branches: [#{JSON.encode!(base_branch)}]

    permissions:
      contents: read
      id-token: write

    jobs:
      build:
        runs-on: ubuntu-latest
        steps:
          - uses: actions/checkout@v4
          - uses: jdx/mise-action@v2
            with:
              mise_toml: |
                [tools]
                tuist = "latest"
          # GitHub's Ubuntu image ships Bazelisk as `bazel`; it reads .bazelversion.
          - run: tuist bazel setup
          - run: bazel build //...
          - run: bazel test //... --test_output=errors
    """
  end
end
