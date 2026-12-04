defmodule Atlas.MCP.Tools.ResumeTuistKuraRollout do
  @moduledoc "Resumes a paused Tuist Kura fleet rollout, as the server's /ops/kura/rollouts page's resume does."

  use Atlas.MCP.Tool,
    name: "resume_tuist_kura_rollout",
    schema: %{
      "type" => "object",
      "properties" => %{
        "id" => %{"type" => "string", "format" => "uuid", "description" => "Rollout UUID from get_tuist_kura_rollout."},
        "expected_paused_at" => %{
          "type" => "string",
          "format" => "date-time",
          "description" => "The rollout's paused_at exactly as get_tuist_kura_rollout returned it."
        },
        "reason" => %{"type" => "string", "minLength" => 1, "maxLength" => 1000}
      },
      "required" => ~w(id expected_paused_at reason),
      "additionalProperties" => false
    },
    output_schema: Atlas.MCP.Tools.GetTuistKuraRollout.output_schema()

  alias Atlas.Audit
  alias Atlas.MCP.Tool
  alias Atlas.TuistFeatureFlags
  alias Atlas.TuistServer
  alias Atlas.Users

  @impl EMCP.Tool
  def description do
    "Resume a paused Kura fleet rollout in the Tuist server (production), the same as Resume on /ops/kura/rollouts: " <>
      "open deployments of unconverged servers are cancelled and re-minted, baselines are re-captured and the current " <>
      "wave re-enters its gate with a fresh one-hour deadline. Requires feature_flags:write. Read get_tuist_kura_rollout " <>
      "first and pass its rollout id and paused_at as expected_paused_at, with a reason. The resume is refused (409) when " <>
      "the rollout paused again since that read (stale_revision) or is no longer paused (not_resumable): re-read before " <>
      "deciding again. Never retries automatically. Abort and expedite stay on the ops page. Each resume needs the " <>
      "approval of the person you work for: the first call files a request and returns a link, the person approves it " <>
      "in Atlas, and the same call with identical arguments then runs once. Never approve it yourself."
  end

  def execute(conn, args) do
    user = Tool.current_user(conn)
    opts = TuistFeatureFlags.execution_opts(conn)

    result =
      with :ok <- validate_interface(opts),
           :ok <- authorize(user),
           :ok <- validate(args),
           :ok <- TuistFeatureFlags.approve_write(user, "resume-kura-rollout", args, opts) do
        attrs =
          args
          |> Map.delete("id")
          |> Map.put("actor", %{"id" => user.id, "email" => user.email})
          |> Map.put("interface", Keyword.get(opts, :interface, "mcp"))

        TuistServer.resume_kura_rollout(args["id"], attrs)
      end

    record(user, args, result, opts)
  end

  defp validate_interface(opts) do
    if Keyword.get(opts, :interface, "mcp") in ~w(mcp worker api),
      do: :ok,
      else: {:error, "Unsupported Tuist Kura rollout tool interface."}
  end

  defp authorize(%Users.User{} = user) do
    if Users.has_scope?(user, "feature_flags:write"),
      do: :ok,
      else: {:error, "Resuming a Tuist Kura rollout requires the feature_flags:write scope."}
  end

  defp authorize(_user), do: {:error, "Resuming a Tuist Kura rollout requires an authenticated user."}

  defp validate(args) do
    with true <- is_map(args),
         :ok <- validate_schema(args),
         {:ok, _} <- Ecto.UUID.cast(args["id"]),
         {:ok, _, _} <- DateTime.from_iso8601(args["expected_paused_at"]),
         true <- String.trim(args["reason"]) != "" do
      :ok
    else
      _ -> {:error, "Pass a rollout id UUID, its paused_at as expected_paused_at (ISO 8601) and a non-blank reason."}
    end
  end

  defp validate_schema(args) do
    input_schema()
    |> ExJsonSchema.Schema.resolve()
    |> ExJsonSchema.Validator.validate(args)
  end

  defp record(user, args, result, opts) do
    metadata =
      if(is_map(args), do: Map.take(args, ~w(expected_paused_at reason)), else: %{})
      |> Map.put("status", if(match?({:ok, _}, result), do: "ok", else: "error"))

    target_id = if is_map(args) and is_binary(args["id"]), do: args["id"]

    Audit.record(
      "tuist_kura_rollout.resumed",
      %{target_type: "tuist_kura_rollout", target_id: target_id, target_label: target_id, metadata: metadata},
      actor: user,
      interface: Keyword.get(opts, :interface, "mcp")
    )

    result
  end
end
