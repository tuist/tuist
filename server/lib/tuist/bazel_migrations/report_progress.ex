defmodule Tuist.BazelMigrations.ReportProgress do
  @moduledoc "The migration agent's bounded, user-visible activity updates."
  use Condukt.Tool

  alias Tuist.BazelMigrations

  # Only the shape of an edit leaves the worker, never paths, values or custom identifiers.
  @rules ~w(cc_library cc_binary cc_test bazel_dep module filegroup genrule test_suite alias)
  @attributes ~w(name srcs hdrs deps copts linkopts includes defines data visibility version)

  def fragment("Write", %{"content" => text}), do: outline(text)
  def fragment("Edit", %{"edits" => edits}) when is_list(edits), do: Enum.find_value(edits, &fragment("Edit", &1))
  def fragment("Edit", %{"newText" => text}), do: outline(text)
  def fragment("Edit", %{"new_text" => text}), do: outline(text)
  def fragment(_, _), do: nil

  defp outline(text) when is_binary(text) do
    lines =
      text
      |> String.splitter("\n")
      |> Stream.map(&String.trim_leading/1)
      |> Stream.map(fn line ->
        case Regex.run(~r/^([a-z_]+)\s*([=(])/, line) do
          [_, rule, "("] when rule in @rules -> rule <> "("
          [_, attr, "="] when attr in @attributes -> "  " <> attr <> " = …,"
          _ -> nil
        end
      end)
      |> Stream.reject(&is_nil/1)
      |> Enum.take(4)

    case lines do
      [] ->
        nil

      [first | rest] ->
        attrs = Enum.take_while(rest, &String.starts_with?(&1, " "))

        cond do
          String.starts_with?(first, " ") -> Enum.join([first | attrs], "\n")
          attrs == [] -> first <> "…)"
          true -> Enum.join([first | attrs] ++ [")"], "\n")
        end
    end
  end

  defp outline(_), do: nil

  # Compose labels without storing arbitrary model output or repository contents.
  @actions ~w(Reading Mapping Tracing Resolving Generating Porting Writing Building Running Comparing Adjusting Debugging Rechecking)
  @subjects [
    "CMake targets",
    "Bazel rules",
    "module dependencies",
    "generated headers",
    "include paths",
    "compiler flags",
    "linker flags",
    "library targets",
    "executables",
    "test fixtures",
    "CTest cases",
    "Bazel tests",
    "build actions",
    "toolchain settings",
    "build files",
    "the dependency graph",
    "the migration guide"
  ]

  @shapes ~w(directory_tree dependency_graph code blocks tests mirrors)
  @motions ~w(connect assemble pulse flow scatter)

  @impl true
  def name(_opts), do: "ReportProgress"

  @impl true
  def description(_opts) do
    "Update the user's live task and particle illustration together when your work changes. " <>
      "Choose the shape and motion that explain the work, such as mirrors with pulse for comparing builds. This never certifies a check."
  end

  @impl true
  def parameters(_opts) do
    %{
      type: "object",
      properties: %{
        action: %{type: "string", enum: @actions},
        subject: %{type: "string", enum: @subjects},
        shape: %{type: "string", enum: @shapes},
        motion: %{type: "string", enum: @motions},
        intensity: %{type: "number", minimum: 0, maximum: 1},
        nodes: %{type: "integer", minimum: 3, maximum: 32, description: "Illustrative density, not a measured count."}
      },
      required: ~w(action subject shape motion intensity nodes),
      additionalProperties: false
    }
  end

  @impl true
  def replay_safe?, do: true

  defguardp valid_visual(shape, motion, intensity, nodes)
            when shape in @shapes and motion in @motions and is_number(intensity) and intensity >= 0 and intensity <= 1 and
                   nodes in 3..32

  @impl true
  def call(
        %{
          "action" => action,
          "subject" => subject,
          "shape" => shape,
          "motion" => motion,
          "intensity" => intensity,
          "nodes" => nodes
        } = args,
        %{opts: opts}
      )
      when map_size(args) == 6 and action in @actions and subject in @subjects and
             valid_visual(shape, motion, intensity, nodes) do
    visual = Map.drop(args, ~w(action subject))

    case BazelMigrations.report_agent_progress(Keyword.fetch!(opts, :migration_id), action <> " " <> subject, visual) do
      :ok -> {:ok, "Activity updated."}
      {:error, _} -> {:error, "The agent step is no longer running."}
    end
  end

  def call(_, _),
    do: {:error, "Choose an action, subject, shape and motion from the schema, intensity from 0 to 1 and 3 to 32 nodes."}
end
