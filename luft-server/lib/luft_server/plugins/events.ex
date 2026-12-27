defmodule LuftServer.Plugins.Events do
  @moduledoc """
  One log line each time someone opens, queries, acts on, saves, publishes or
  deletes a plugin, or is refused. Git keeps only changes that went through, so
  without these nobody could tell who read an organization's records.

  Each line names the event, its outcome, the person, their session, the
  organization and the plugin. A request's client address and user agent are
  already in its Logger metadata (`LuftServerWeb.Plugs.ClientContext`); work
  done in a thread names the thread instead. Lines go to stdout like
  `LuftServer.AuthEvents`' and never carry record contents, filters, search
  text, action input or a refusal's message, which can quote any of them.
  """
  require Logger

  @doc """
  Logs `event` with the outcome of `result`. `scope` is what loading the
  person's scope answered, which can be the refusal itself. Names in `fields` can come straight
  from a request, so one that couldn't name anything is logged as `invalid`.
  """
  def log(event, result, scope, fields) do
    metadata = Enum.map(fields, fn {key, value} -> {key, name(value)} end)
    outcome = outcome(result)

    Logger.info(
      "plugin #{event} #{outcome}",
      [plugin_event: event, plugin_outcome: outcome, organization_id: organization_id(scope)] ++
        metadata ++ read(result)
    )
  end

  defp organization_id({:ok, scope}), do: scope.organization_id
  defp organization_id(_refused), do: nil

  defp outcome({:ok, _}), do: :success
  defp outcome({:park, _, _}), do: :asked
  defp outcome({:error, reason}) when is_atom(reason), do: reason
  defp outcome({:error, _message}), do: :invalid

  # How much a query returned, and from where: what tells paging through a whole
  # collection from looking at one screen.
  defp read({:ok, %{"items" => items, "offset" => offset, "total" => total}}),
    do: [plugin_offset: min(offset, total), plugin_returned: length(items)]

  defp read(_result), do: []

  defp name(value) when is_nil(value) or is_integer(value), do: value

  defp name(value) when is_binary(value),
    do: if(value =~ ~r/\A[\w-]{1,64}\z/, do: value, else: "invalid")

  defp name(_value), do: "invalid"
end
