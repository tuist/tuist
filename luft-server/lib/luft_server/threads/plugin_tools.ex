defmodule LuftServer.Threads.PluginTools do
  @moduledoc "Lets a person create, edit and delete organization plugins by asking in a thread."

  import Ecto.Query, only: [from: 2]

  alias LuftServer.Git
  alias LuftServer.Plugins
  alias LuftServer.Plugins.Events
  alias LuftServer.Plugins.Release
  alias LuftServer.Repo
  alias LuftServer.Sessions
  alias LuftServer.Threads
  alias LuftServer.Threads.AskUser
  alias LuftServer.Threads.Cards
  alias LuftServer.Threads.Message
  alias LuftServer.Threads.PublishPlugin
  alias LuftServer.Threads.Thread
  alias LuftServer.Tuist.Scope
  alias LuftServer.Workspaces.Records

  @doc "The tools, or none while this server has no Git storage to keep plugins in."
  def tools(run) do
    if Git.available?(), do: definitions(run), else: []
  end

  defp definitions(run) do
    id = %{type: "string", pattern: "^[a-z][a-z0-9-]{0,63}$"}

    [
      Condukt.tool(
        name: "list_plugins",
        description:
          "List the organization's plugins with their id, name and icon. Use it to find the plugin a person means before editing or deleting it.",
        parameters: %{type: "object", properties: %{}, additionalProperties: false},
        call: fn _, _ -> request(run, &Plugins.list/1) end,
        replay_safe: true,
        read_only: true
      ),
      Condukt.tool(
        name: "save_plugin",
        description:
          "Create a plugin, or change the name or icon of the one with this id, when the person asks for it. It appears in everyone's sidebar within about 15 seconds, without approval, and stays empty until publish_plugin gives it data, logic or screens. To create, choose a short new id and give both name and icon; list_plugins first so you do not overwrite another plugin. To edit, keep the id and give only what changes. The result's created says which happened.",
        parameters: %{
          type: "object",
          properties: %{
            id: id,
            name: %{type: "string", minLength: 1, maxLength: 40},
            icon: %{type: "string", enum: Plugins.icons()}
          },
          required: ["id"],
          additionalProperties: false
        },
        call: fn args, _ ->
          request(run, {:save, args["id"], nil}, &Plugins.save(&1, args["id"], args))
        end,
        replay_safe: true
      ),
      Condukt.tool(
        name: "delete_plugin",
        description:
          "Delete a plugin and its records for the whole organization, only when the person asks to delete that plugin. If more than one could match, ask which. A plugin that is only a name and icon goes at once. For any other, Luft itself says what is lost and asks, and this call waits for the answer, so don't ask with ask_user as well.",
        parameters: %{
          type: "object",
          properties: %{id: id},
          required: ["id"],
          additionalProperties: false
        },
        call: &delete(run, &1, &2),
        wake: fn :timeout, args, context -> delete(run, args, context) end,
        replay_safe: true
      ),
      Condukt.tool(
        name: "plugin_guide",
        description:
          "How to write a plugin version for publish_plugin: the contract, the Lua functions, tests, migrations and screen components, with an example.",
        parameters: %{type: "object", properties: %{}, additionalProperties: false},
        call: fn _, _ -> File.read(Application.app_dir(:luft_server, "priv/plugins/guide.md")) end,
        replay_safe: true,
        read_only: true
      ),
      Condukt.tool(
        name: "read_plugin",
        description:
          "Read a plugin's live version: its app, logic, tests and screen as publish_plugin takes them. Start every edit from it. It returns no records.",
        parameters: %{
          type: "object",
          properties: %{id: id},
          required: ["id"],
          additionalProperties: false
        },
        call: fn args, _ -> request(run, &Release.source(&1, args["id"])) end,
        replay_safe: true,
        read_only: true
      ),
      {PublishPlugin, run: run}
    ]
  end

  defp delete(run, %{"id" => id} = args, context) do
    request_id = Uniq.UUID.uuid5(:oid, "delete_plugin:#{run.id}:#{context[:tool_call_id]}")

    case Threads.user_question(run, request_id) do
      nil ->
        request(run, {:delete, id, nil}, fn scope ->
          with :ok <- Plugins.exists(scope, id),
               {:ok, %{} = held} <- Release.held(scope, id) do
            ask(run, request_id, args, deletion(id, held), %{"base_id" => held.base_id})
          else
            {:ok, nil} -> deleted(scope, id)
            error -> error
          end
        end)

      %{decision: %{"status" => "pending"}} ->
        {:park, args, timeout: to_timeout(day: 1)}

      %{decision: %{"answer" => %{"option_id" => "delete"}, "plan" => plan} = decision} = question ->
        request(run, {:delete, id, decision["answered_by_id"]}, fn scope ->
          with :ok <- approved(run, question),
               :ok <- Plugins.exists(scope, id),
               {:ok, held} <- Release.held(scope, id),
               :ok <- same_version(held, plan) do
            deleted(scope, id)
          else
            # This call deleted it before and never got to say so.
            {:error, :not_found} -> {:ok, %{deleted: id}}
            error -> error
          end
        end)

      %{decision: decision} ->
        {:ok, %{deleted: nil, answer: get_in(decision, ["answer", "text"]) || "dismissed"}}
    end
  end

  defp deleted(scope, id), do: with(:ok <- Plugins.delete(scope, id), do: {:ok, %{deleted: id}})

  # Without a branch, an earlier try already moved it aside.
  defp same_version(nil, _plan), do: :ok
  defp same_version(%{base_id: id}, %{"base_id" => id}), do: :ok

  defp same_version(_held, _plan),
    do:
      {:error, "Someone published another version meanwhile, so nothing was deleted. Ask again."}

  defp deletion(id, held) do
    %{
      "question" =>
        "Delete the plugin #{id} for everyone in the organization? It removes its screens, its actions and #{count(held.records, "record")}. Only whoever runs Luft can bring them back.",
      "options" => [
        %{"id" => "delete", "label" => "Delete plugin"},
        %{"id" => "cancel", "label" => "Keep it"}
      ],
      "allow_other" => true
    }
  end

  def count(1, thing), do: "1 #{thing}"
  def count(n, thing), do: "#{n} #{thing}s"

  @doc """
  Asks the person a question Luft wrote and parks the call. `plan` keeps what
  they were told, so that the answer can't approve anything else.
  """
  def ask(run, request_id, args, question, plan) do
    with {:ok, question} <- AskUser.validate(question),
         {:ok, source} <-
           if(Cards.available?(), do: Cards.build_decision(question), else: {:ok, nil}),
         {:ok, _} <- Threads.ask_user(run, request_id, Map.put(question, "plan", plan), source) do
      {:park, args, timeout: to_timeout(day: 1)}
    else
      {:error, reason} -> {:error, message(reason)}
    end
  end

  @doc """
  Runs `fun` with the asking person's scope, outside the transaction that loads
  it, and words its error for the agent. `event` is `{name, plugin id, who
  approved it}` for what `LuftServer.Plugins.Events` records.
  """
  def request(run, event \\ nil, fun) do
    scope = scope(run)
    result = with {:ok, scope} <- scope, do: fun.(scope)
    if event, do: log(event, result, scope, run)
    with {:error, reason} <- result, do: {:error, message(reason)}
  end

  defp log({name, id, approved_by}, result, scope, run) do
    # Who asked, even when they have lost access since.
    asked = Repo.get(Message, run.message_id)

    Events.log(name, result, scope,
      user_sub: asked && to_string(asked.author_id),
      session_id: asked && asked.author_session_id,
      plugin: id,
      thread_id: run.thread_id,
      approved_by: approved_by
    )
  end

  @doc "The asking person's current access, if this run still owns the thread."
  def scope(run) do
    case Threads.with_attempt(run, fn _thread, fresh -> Records.author(fresh, &{:ok, &1}) end) do
      {:ok, result} -> result
      error -> error
    end
  end

  @doc """
  Whether the person who answered `question` may change plugins now. Anyone in
  the thread can answer, including people who can only read the organization.
  """
  def approved(run, question) do
    answer =
      Repo.one(
        from m in Message,
          where:
            m.thread_id == ^run.thread_id and m.kind == "human" and
              m.position > ^question.position and
              m.author_id == ^question.decision["answered_by_id"],
          order_by: m.position,
          limit: 1
      )

    with %Message{author_session_id: session_id} <- answer,
         session when not is_nil(session) <- Sessions.get_by_id(session_id),
         thread = Repo.get!(Thread, run.thread_id),
         {:ok, %{can_create_threads: true}} <- Scope.load(session, thread.account_handle) do
      :ok
    else
      {:error, :tuist_unavailable} -> {:error, :unavailable}
      _ -> {:error, :approver_forbidden}
    end
  end

  @doc "What to tell the agent about a plugin error."
  def message(:organization_required),
    do: "Plugins belong to organizations. This thread is in a personal account."

  def message(:forbidden), do: "This person can't change plugins in this organization."

  def message(:approver_forbidden),
    do:
      "The person who answered can't change plugins in this organization, so nothing was changed. Someone who can has to agree."

  def message(:not_found),
    do: "Not found, or this person no longer has access. Use list_plugins."

  def message(:invalid_id),
    do: "Use 1 to 64 lowercase letters, digits or hyphens, starting with a letter."

  def message(:invalid_name), do: "Give a name of 1 to 40 characters on one line."
  def message(:invalid_icon), do: "Give one of these icons: #{Enum.join(Plugins.icons(), ", ")}."

  def message(:too_many_plugins),
    do: "This organization has the most plugins allowed. Delete one first."

  def message(:unavailable),
    do: "Plugin storage didn't answer, so the result is unknown. Check list_plugins."

  def message(:repository_missing),
    do:
      "This organization's plugin storage is missing, so nothing was read or changed. Retrying won't help: whoever runs Luft has to restore it. Say so; don't say there are no plugins."

  def message(:revision_conflict),
    do: "People are changing this plugin's records too quickly to publish now. Try again."

  def message(reason) when reason in [:damaged_plugin, :damaged_record, :too_large],
    do:
      "This plugin's stored files can't be read, so nothing was changed. Whoever runs Luft has to repair them."

  def message(reason), do: reason
end
