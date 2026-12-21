defmodule Atlas.MCP.Tools.GetTuistRunnerImageRollout do
  @moduledoc "Reads a Tuist runner image rollout from the server's database, so its verdicts outlive the server logs."

  use Atlas.MCP.Tool,
    name: "get_tuist_runner_image_rollout",
    schema: %{
      "type" => "object",
      "properties" => %{
        "id" => %{
          "type" => "string",
          "format" => "uuid",
          "description" => "Rollout UUID. Omit for the platform's active (running or paused) rollout, or its latest."
        },
        "platform" => %{
          "type" => "string",
          "enum" => ["macos", "linux"],
          "description" => "Which runner image's rollouts to read when id is omitted. Defaults to macos."
        }
      }
    },
    # The inner records are owned by the Tuist server's internal
    # /runners/image-rollout endpoint (see
    # Atlas.TuistServer.get_runner_image_rollout/3), so only the top-level
    # envelope is modeled here.
    output_schema: %{
      "type" => "object",
      "additionalProperties" => true,
      "required" => ["rollout", "lines", "waves", "events"],
      "properties" => %{
        "rollout" => %{"type" => "object"},
        "lines" => %{"type" => "array", "items" => %{"type" => "object"}},
        "waves" => %{"type" => "array", "items" => %{"type" => "object"}},
        "events" => %{"type" => "array", "items" => %{"type" => "object"}},
        "holds" => %{"type" => "array", "items" => %{"type" => "object"}}
      }
    }

  alias Atlas.MCP.Tools.TuistPostgres
  alias Atlas.TuistServer

  @impl EMCP.Tool
  def description do
    "Read a runner image rollout in the Tuist server (production): a macOS runner-image or Linux linux-runner-image " <>
      "release rolled out line by line in account waves (wave 0 soaks 15 minutes, waves 1 to 3 soak 5, a wave that " <>
      "does not finish within two hours pauses). Returns the release, platform, status (running, paused, completed, " <>
      "aborted, superseded), mode, current wave and when it started, and the pause reason. For each line: its candidate " <>
      "pool, baseline and target images, when it was staged, its probe's result and run URL, when its candidate pool " <>
      "opened and closed, and when it was promoted with the gate's verdict (gate judged or soak_only, and the candidate " <>
      "and control job and failure counts it saw). Also the number of accounts in each wave and the 50 newest audit " <>
      "events, and the platform's line holds in force (holds): each held line's image, the image it replaced, who " <>
      "held it and why, and its status: staging while a rollback's image downloads to the line's hosts (hosts_holding " <>
      "of hosts_serving; it switches at three quarters), then held. Read-only."
  end

  def execute(_conn, args) do
    with :ok <- TuistPostgres.ensure_available(),
         {:ok, id} <- rollout_id(args),
         {:ok, platform} <- platform(args) do
      TuistServer.get_runner_image_rollout(id, platform)
    end
  end

  defp rollout_id(%{"id" => id}) when is_binary(id) do
    case Ecto.UUID.cast(id) do
      {:ok, uuid} -> {:ok, uuid}
      :error -> {:error, "id must be a rollout UUID."}
    end
  end

  defp rollout_id(%{"id" => nil}), do: {:ok, nil}
  defp rollout_id(%{"id" => _id}), do: {:error, "id must be a rollout UUID."}
  defp rollout_id(_args), do: {:ok, nil}

  defp platform(%{"platform" => platform}) when platform in ["macos", "linux"], do: {:ok, platform}
  defp platform(%{"platform" => nil}), do: {:ok, "macos"}
  defp platform(%{"platform" => _platform}), do: {:error, "platform must be macos or linux."}
  defp platform(_args), do: {:ok, "macos"}
end
