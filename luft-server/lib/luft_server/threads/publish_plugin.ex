defmodule LuftServer.Threads.PublishPlugin do
  @moduledoc """
  Publishes a plugin version after a person in the thread agrees.

  The question belongs to this one tool call, whose arguments hold the version,
  so the answer can only publish what was checked. The question's hidden `plan`
  keeps what the person was told: the version it replaces and the data it removes.
  """
  use Condukt.Tool

  alias LuftServer.Git
  alias LuftServer.Plugins
  alias LuftServer.Plugins.Release
  alias LuftServer.Threads
  alias LuftServer.Threads.PluginTools

  @impl true
  def name(_), do: "publish_plugin"

  @impl true
  def description(_) do
    "Give a plugin its data, logic and screens, or replace them with a new version. Call plugin_guide first; it defines every argument. The plugin must exist: create it with save_plugin. Send the whole version, not only what changed; read_plugin returns the live one. Luft runs the tests, builds the screen and rehearses the change on the stored records, and returns what to fix without asking anyone. When everything passes, Luft itself asks the person to publish and this call waits for the answer, so don't ask with ask_user as well. The result says whether it was published; any other answer changed nothing."
  end

  @impl true
  def parameters(_) do
    %{
      type: "object",
      properties: %{
        id: %{type: "string", pattern: "^[a-z][a-z0-9-]{0,63}$"},
        app: %{type: "object", description: "The contract: collections and actions."},
        logic: %{type: "string", description: "Lua that defines a function for each action."},
        tests: %{type: "string", description: "Lua that defines at least one test."},
        screen: %{
          type: "string",
          description:
            "TSX for the screens. Without it Luft shows the records and actions itself."
        },
        migration: %{
          type: "string",
          description:
            "Lua that converts stored records, only when they don't fit the new contract."
        }
      },
      required: ["id", "app"],
      additionalProperties: false
    }
  end

  @impl true
  def replay_safe?, do: true

  @impl true
  def call(args, context) do
    run = context.opts[:run]
    request_id = Uniq.UUID.uuid5(:oid, "publish_plugin:#{run.id}:#{context.tool_call_id}")

    case Threads.user_question(run, request_id) do
      nil -> ask(run, request_id, args)
      message -> answered(run, request_id, args, message)
    end
  end

  @impl true
  def wake(:timeout, args, context), do: call(args, context)

  defp ask(run, request_id, %{"id" => id} = args) do
    with {:ok, scope} <- PluginTools.scope(run),
         :ok <- Plugins.exists(scope, id),
         {:ok, plan} <- Release.check(scope, id, version(args)),
         {:ok, question} <- question(id, args, plan) do
      PluginTools.ask(run, request_id, args, question, %{
        "base" => plan.base,
        "base_id" => plan.base_id,
        "removed" => Enum.map(plan.removed, &Tuple.to_list/1)
      })
    else
      {:error, reason} -> {:error, PluginTools.message(reason)}
    end
  end

  defp answered(_run, _request_id, args, %{decision: %{"status" => "pending"}}),
    do: {:park, args, timeout: to_timeout(day: 1)}

  defp answered(
         run,
         request_id,
         args,
         %{decision: %{"answer" => %{"option_id" => "publish"}} = decision} = question
       ) do
    plan = %{
      base: decision["plan"]["base"],
      base_id: decision["plan"]["base_id"],
      removed: Enum.map(decision["plan"]["removed"], &List.to_tuple/1),
      request_id: request_id,
      approved_by: decision["answered_by_id"]
    }

    with {:ok, scope} <- PluginTools.scope(run),
         :ok <- PluginTools.approved(run, question),
         :ok <- Plugins.exists(scope, args["id"]),
         {:ok, number} <- Release.publish(scope, args["id"], version(args), plan),
         :ok <- kept(scope, args["id"]) do
      {:ok, Jason.encode!(%{published: true, version: number})}
    else
      {:error, reason} -> {:error, PluginTools.message(reason)}
    end
  end

  defp answered(_run, _request_id, _args, %{decision: decision}) do
    {:ok,
     Jason.encode!(%{
       published: false,
       answer: get_in(decision, ["answer", "text"]) || "dismissed"
     })}
  end

  # Someone can delete the plugin while a version is being published. The new
  # branch then goes the way of the deleted one.
  defp kept(scope, id) do
    with {:error, :not_found} <- Plugins.exists(scope, id),
         :ok <- Git.session(scope.organization_id, &Release.archive(&1, id)) do
      {:error, :not_found}
    else
      _ -> :ok
    end
  end

  defp version(args), do: Map.take(args, ~w(app logic tests screen migration))

  # Written by Luft, never by the agent: this is what the person agrees to.
  defp question(id, args, plan) do
    actions = args["app"]["actions"] || []

    losses =
      case plan.removed do
        [] ->
          nil

        removed ->
          "It removes data: #{Enum.map_join(removed, "; ", fn {title, n} -> "#{title} (#{n})" end)}."
      end

    parts = [
      "Publish version #{(plan.base || 0) + 1} of the plugin #{id} for everyone in the organization?",
      losses,
      if(plan.changed > 0, do: "It converts #{PluginTools.count(plan.changed, "record")}."),
      if(actions != [],
        do:
          "It offers #{PluginTools.count(length(actions), "action")}, which can change only this plugin's records."
      )
    ]

    text = parts |> Enum.reject(&is_nil/1) |> Enum.join(" ")

    # Nobody can agree to a loss they aren't shown, so nothing is cut short.
    if String.length(text) > 500 do
      {:error,
       "This version removes more than one question can name. Split the removals over several versions."}
    else
      {:ok,
       %{
         "question" => text,
         "options" => [
           %{
             "id" => "publish",
             "label" => if(losses, do: "Publish and remove data", else: "Publish")
           },
           %{"id" => "cancel", "label" => "Don't publish"}
         ],
         "allow_other" => true
       }}
    end
  end
end
