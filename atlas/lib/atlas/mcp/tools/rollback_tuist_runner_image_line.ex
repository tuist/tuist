defmodule Atlas.MCP.Tools.RollbackTuistRunnerImageLine do
  @moduledoc "Rolls a Tuist runner image line back to an image it ran before and holds it there."

  use Atlas.MCP.Tool,
    name: "rollback_tuist_runner_image_line",
    schema: %{
      "type" => "object",
      "properties" => %{
        "line" => %{
          "type" => "string",
          "pattern" => "^[a-z0-9][a-z0-9.-]*\\.(stacked|standalone)$|^linux\\.[0-9]+vcpu-[0-9]+gb$",
          "description" => "The line, as get_tuist_runner_image_rollout names it, such as bundle-26.stacked."
        },
        "image" => %{
          "type" => "string",
          "pattern" => "@sha256:[a-f0-9]{64}$",
          "description" => "The image to go back to, pinned by digest: a baseline or promoted target of this line."
        },
        "now" => %{
          "type" => "boolean",
          "description" =>
            "Switch at once instead of after three quarters of the line's hosts staged the image. Every new runner then waits on the image's download (up to about 100 GB on macOS)."
        },
        "reason" => %{"type" => "string", "minLength" => 1, "maxLength" => 1000}
      },
      "required" => ~w(line image reason),
      "additionalProperties" => false
    },
    output_schema: %{
      "type" => "object",
      "additionalProperties" => true,
      "required" => ["hold"],
      "properties" => %{"hold" => %{"type" => "object"}}
    }

  alias Atlas.Audit
  alias Atlas.MCP.Tool
  alias Atlas.TuistFeatureFlags
  alias Atlas.TuistServer
  alias Atlas.Users

  @impl EMCP.Tool
  def description do
    "Roll a runner image line in the Tuist server (production) back to an image it ran before, and hold it there. " <>
      "The image must be a baseline or promoted target of the line in its rollout history (read " <>
      "get_tuist_runner_image_rollout). The line's hosts download the image in the background while its pools keep " <>
      "serving, and the line switches once three quarters of them hold it, so no job waits on the download; pass " <>
      "now: true only when the current image is worse than that wait. Sandbox warm pools keep their image. The line " <>
      "then stays held: no release moves it until lift_tuist_runner_image_line_hold. Progress is the hold's status " <>
      "(staging with hosts_holding of hosts_serving, then held) in get_tuist_runner_image_rollout. Refused (409) when " <>
      "the line is already held: lift it first. Requires feature_flags:write. Never retries automatically. Each call " <>
      "needs the approval of the person you work for: the first call files a request and returns a link, the person " <>
      "approves it in Atlas, and the same call with identical arguments then runs once. Never approve it yourself."
  end

  def execute(conn, args) do
    user = Tool.current_user(conn)
    opts = TuistFeatureFlags.execution_opts(conn)

    result =
      with :ok <- validate_interface(opts),
           :ok <- authorize(user),
           :ok <- validate(args),
           :ok <- TuistFeatureFlags.approve_write(user, "rollback-runner-image-line", args, opts) do
        attrs =
          args
          |> Map.delete("line")
          |> Map.put("actor", %{"id" => user.id, "email" => user.email})
          |> Map.put("interface", Keyword.get(opts, :interface, "mcp"))

        TuistServer.rollback_runner_image_line(args["line"], attrs)
      end

    record(user, args, result, opts)
  end

  defp validate_interface(opts) do
    if Keyword.get(opts, :interface, "mcp") in ~w(mcp worker api),
      do: :ok,
      else: {:error, "Unsupported Tuist runner image tool interface."}
  end

  defp authorize(%Users.User{} = user) do
    if Users.has_scope?(user, "feature_flags:write"),
      do: :ok,
      else: {:error, "Rolling back a Tuist runner image line requires the feature_flags:write scope."}
  end

  defp authorize(_user), do: {:error, "Rolling back a Tuist runner image line requires an authenticated user."}

  defp validate(args) do
    with true <- is_map(args),
         :ok <- input_schema() |> ExJsonSchema.Schema.resolve() |> ExJsonSchema.Validator.validate(args),
         true <- String.trim(args["reason"]) != "" do
      :ok
    else
      _ -> {:error, "Pass a line, an image pinned by digest, a non-blank reason and optionally now."}
    end
  end

  defp record(user, args, result, opts) do
    metadata =
      if(is_map(args), do: Map.take(args, ~w(image now reason)), else: %{})
      |> Map.put("status", if(match?({:ok, _}, result), do: "ok", else: "error"))

    line = if is_map(args) and is_binary(args["line"]), do: args["line"]

    Audit.record(
      "tuist_runner_image_line.rolled_back",
      %{target_type: "tuist_runner_image_line", target_id: line, target_label: line, metadata: metadata},
      actor: user,
      interface: Keyword.get(opts, :interface, "mcp")
    )

    result
  end
end
