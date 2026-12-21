defmodule Atlas.MCP.Tools.LiftTuistRunnerImageLineHold do
  @moduledoc "Lifts the hold on a Tuist runner image line, so the next release moves it again."

  use Atlas.MCP.Tool,
    name: "lift_tuist_runner_image_line_hold",
    schema: %{
      "type" => "object",
      "properties" => %{
        "line" => %{
          "type" => "string",
          "pattern" => "^[a-z0-9][a-z0-9.-]*\\.(stacked|standalone)$|^linux\\.[0-9]+vcpu-[0-9]+gb$",
          "description" => "The held line, as get_tuist_runner_image_rollout's holds name it."
        },
        "reason" => %{"type" => "string", "minLength" => 1, "maxLength" => 1000}
      },
      "required" => ~w(line reason),
      "additionalProperties" => false
    },
    output_schema: Atlas.MCP.Tools.RollbackTuistRunnerImageLine.output_schema()

  alias Atlas.Audit
  alias Atlas.MCP.Tool
  alias Atlas.TuistFeatureFlags
  alias Atlas.TuistServer
  alias Atlas.Users

  @impl EMCP.Tool
  def description do
    "Lift the hold on a runner image line in the Tuist server (production), placed by " <>
      "rollback_tuist_runner_image_line, so the next runner image release moves the line again. Nothing moves now. " <>
      "A rollback lifted while still staging stops: the line stays on its current image. Refused (409) when the line " <>
      "is not held. A hold in .github/runner-image-held-lines.json is lifted by removing it from that file instead. " <>
      "Requires feature_flags:write. Never retries automatically. Each call needs the approval of the person you work " <>
      "for: the first call files a request and returns a link, the person approves it in Atlas, and the same call " <>
      "with identical arguments then runs once. Never approve it yourself."
  end

  def execute(conn, args) do
    user = Tool.current_user(conn)
    opts = TuistFeatureFlags.execution_opts(conn)

    result =
      with :ok <- validate_interface(opts),
           :ok <- authorize(user),
           :ok <- validate(args),
           :ok <- TuistFeatureFlags.approve_write(user, "lift-runner-image-line-hold", args, opts) do
        attrs =
          args
          |> Map.delete("line")
          |> Map.put("actor", %{"id" => user.id, "email" => user.email})
          |> Map.put("interface", Keyword.get(opts, :interface, "mcp"))

        TuistServer.lift_runner_image_line_hold(args["line"], attrs)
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
      else: {:error, "Lifting a Tuist runner image line hold requires the feature_flags:write scope."}
  end

  defp authorize(_user), do: {:error, "Lifting a Tuist runner image line hold requires an authenticated user."}

  defp validate(args) do
    with true <- is_map(args),
         :ok <- input_schema() |> ExJsonSchema.Schema.resolve() |> ExJsonSchema.Validator.validate(args),
         true <- String.trim(args["reason"]) != "" do
      :ok
    else
      _ -> {:error, "Pass a line and a non-blank reason."}
    end
  end

  defp record(user, args, result, opts) do
    metadata =
      if(is_map(args), do: Map.take(args, ~w(reason)), else: %{})
      |> Map.put("status", if(match?({:ok, _}, result), do: "ok", else: "error"))

    line = if is_map(args) and is_binary(args["line"]), do: args["line"]

    Audit.record(
      "tuist_runner_image_line.hold_lifted",
      %{target_type: "tuist_runner_image_line", target_id: line, target_label: line, metadata: metadata},
      actor: user,
      interface: Keyword.get(opts, :interface, "mcp")
    )

    result
  end
end
