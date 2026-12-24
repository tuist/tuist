defmodule LuftServer.Threads.PluginTools do
  @moduledoc "Lets a person create, edit and delete organization plugins by asking in a thread."

  alias LuftServer.Git
  alias LuftServer.Plugins
  alias LuftServer.Threads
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
          "Create a plugin, or edit the one with this id, when the person asks for it. A plugin is currently only a name and an icon shown to everyone in the organization; it has no screen, logic or data yet, so say so if they ask for more. Changes appear in Luft within about 15 seconds, without approval. To create, choose a short new id and give both name and icon; list_plugins first so you do not overwrite another plugin. To edit, keep the id and give only what changes. The result's created says which happened.",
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
        call: fn args, _ -> request(run, &Plugins.save(&1, args["id"], args)) end,
        replay_safe: true
      ),
      Condukt.tool(
        name: "delete_plugin",
        description:
          "Delete a plugin for the whole organization, only when the person asks to delete that plugin. If more than one could match, ask which.",
        parameters: %{
          type: "object",
          properties: %{id: id},
          required: ["id"],
          additionalProperties: false
        },
        call: fn args, _ ->
          request(run, fn scope ->
            with :ok <- Plugins.delete(scope, args["id"]), do: {:ok, %{deleted: args["id"]}}
          end)
        end
      )
    ]
  end

  # Checks the run and the asking person's current access, then leaves the
  # transaction before writing to Git.
  defp request(run, fun) do
    with {:ok, {:ok, scope}} <-
           Threads.with_attempt(run, fn _thread, fresh -> Records.author(fresh, &{:ok, &1}) end),
         {:ok, result} <- fun.(scope) do
      {:ok, result}
    else
      {:ok, {:error, reason}} -> {:error, message(reason)}
      {:error, reason} -> {:error, message(reason)}
    end
  end

  defp message(:organization_required),
    do: "Plugins belong to organizations. This thread is in a personal account."

  defp message(:forbidden), do: "This person can't change plugins in this organization."

  defp message(:not_found),
    do: "Not found, or this person no longer has access. Use list_plugins."

  defp message(:invalid_id),
    do: "Use 1 to 64 lowercase letters, digits or hyphens, starting with a letter."

  defp message(:invalid_name), do: "Give a name of 1 to 40 characters on one line."
  defp message(:invalid_icon), do: "Give one of these icons: #{Enum.join(Plugins.icons(), ", ")}."

  defp message(:too_many_plugins),
    do: "This organization has the most plugins allowed. Delete one first."

  defp message(:unavailable),
    do: "Plugin storage didn't answer, so the result is unknown. Check list_plugins."

  defp message(:repository_missing),
    do:
      "This organization's plugin storage is missing, so nothing was read or changed. Retrying won't help: whoever runs Luft has to restore it. Say so; don't say there are no plugins."

  defp message(reason), do: reason
end
