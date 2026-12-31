defmodule TuistWeb.CheckLog do
  @moduledoc """
  What one target of a check run printed (`Tuist.Checks.Logs`), a section of
  the card under the graph or the timeline it was chosen in. It also has what
  is known about the machine it ran on.
  """
  use Phoenix.Component
  use Gettext, backend: TuistWeb.Gettext
  use Noora

  import TuistWeb.CheckGraph, only: [target_icon: 1]
  import TuistWeb.Components.Skeleton

  alias Phoenix.LiveView.JS
  alias Tuist.Checks.Job
  alias Tuist.Checks.Logs
  alias Tuist.Runners.LogFormatter
  alias TuistWeb.CheckGraph
  alias TuistWeb.CheckGraph.Steps

  @done [:passed, :cached]
  # A target can be dozens of steps away from the requested one.
  @max_crumbs 4
  # A shorter log is read at a glance.
  @search_from_lines 20

  @doc """
  The IDs from a target that a trigger asked for to `id`, by the fewest steps.
  """
  def route(targets, id) do
    requested = for %{requested_by: [_ | _], target_id: id} <- targets, into: MapSet.new(), do: id

    dependents =
      Enum.group_by(for(target <- targets, dep <- target.deps, do: {dep, target.target_id}), &elem(&1, 0), &elem(&1, 1))

    route([[id]], [], dependents, requested, MapSet.new([id])) || [id]
  end

  defp route([], [], _dependents, _requested, _seen), do: nil
  defp route([], next, dependents, requested, seen), do: route(Enum.reverse(next), [], dependents, requested, seen)

  defp route([[id | _] = path | paths], next, dependents, requested, seen) do
    waiting = Map.get(dependents, id, [])

    if id in requested or waiting == [] do
      path
    else
      new = Enum.reject(waiting, &(&1 in seen))
      next = Enum.reduce(new, next, &[[&1 | path] | &2])
      route(paths, next, dependents, requested, MapSet.union(seen, MapSet.new(new)))
    end
  end

  attr :id, :string, required: true
  attr :target, :map, required: true
  attr :chosen, :boolean, default: false, doc: "Whether the reader chose the target, which brings its log into view."
  attr :targets, :list, required: true, doc: "Every target, from `TuistWeb.CheckGraph.Steps`."
  attr :route, :list, required: true, doc: "What `route/2` returns."

  attr :grouped, :boolean, default: false, doc: "Whether the graph draws the target only as part of a group."

  attr :log, :any,
    required: true,
    doc: "What `Tuist.Checks.Logs.read/2` returns, `:loading`, `:failed` or `:members_only`."

  attr :search, :string, required: true
  attr :now, DateTime, required: true
  attr :full_logs, :list, required: true, doc: "The jobs whose whole log is worth reading, as `{job, path}`."
  attr :path, :any, required: true, doc: "The page's path with these params changed; nil removes one."

  def check_log(assigns) do
    crumbs = if assigns.grouped, do: assigns.route |> Enum.drop(-1) |> crumbs(), else: []
    searchable = match?(%{total: total} when total > @search_from_lines, assigns.log)
    assigns = assign(assigns, crumbs: crumbs, searchable: searchable)

    ~H"""
    <.card_section
      id={@id}
      class="check-log"
      role="region"
      phx-hook="CheckLog"
      data-chosen={@chosen && @target.target_id}
      aria-label={
        dgettext("dashboard_checks", "Log of %{target}",
          target: CheckGraph.full_name(@target.target_id)
        )
      }
    >
      <div data-part="header">
        <span
          data-part="icon"
          data-status={@target.status}
          role="img"
          aria-label={CheckGraph.status_label(@target.status)}
        ><.target_icon status={@target.status} /></span>
        <div data-part="heading">
          <h3 title={CheckGraph.path(@target.target_id)}>{CheckGraph.path(@target.target_id)}</h3>
          <div data-part="route">
            <span>{origin(@target)}</span>
            <span :if={@crumbs != []} aria-hidden="true">·</span>
            <span :if={@crumbs != []}>{dgettext("dashboard_checks", "Needed by")}</span>
            <%= for {crumb, index} <- Enum.with_index(@crumbs) do %>
              <.chevron_right :if={index > 0} />
              <span :if={is_integer(crumb)}>
                {dngettext("dashboard_checks", "%{count} more", "%{count} more", crumb)}
              </span>
              <.link :if={is_binary(crumb)} patch={@path.(%{"target" => crumb})} title={crumb}>
                {CheckGraph.name(crumb)}
              </.link>
            <% end %>
          </div>
        </div>
        <span data-part="duration">{CheckGraph.duration(@target, @now)}</span>
        <.link_button
          :for={{job, path} <- @full_logs}
          navigate={path}
          label={full_log_label(job, @full_logs)}
          variant="secondary"
          size="medium"
          underline
        />
        <.dismiss_icon
          id={"#{@id}-close"}
          size="large"
          phx-click={JS.patch(@path.(%{"target" => ""}))}
        />
      </div>
      <div :if={@searchable} data-part="tools">
        <.form
          for={%{}}
          id={"#{@id}-search-form"}
          phx-change="search_log"
          phx-submit="search_log"
        >
          <.text_input
            type="search"
            id={"#{@id}-search-#{CheckGraph.digest(@target.target_id)}"}
            name="search"
            placeholder={dgettext("dashboard_checks", "Search log...")}
            show_suffix={false}
            value={@search}
            phx-debounce="200"
          />
        </.form>
        <span data-part="count" aria-live="polite">{count(
          @log,
          @search
        )}</span>
      </div>
      <p :if={notice = notice(@log, @target)} data-part="notice">
        {notice}
      </p>
      <div
        id={"#{@id}-lines-#{CheckGraph.digest(@target.target_id)}"}
        data-part="lines"
        phx-hook="ScrollToTail"
        tabindex="0"
        role="log"
        aria-live="off"
        aria-label={dgettext("dashboard_checks", "Log")}
      >
        <div :if={@log == :loading and @target.log_bytes > 0} data-part="loading" aria-busy="true">
          <.skeleton_box width="40%" height="14px" />
          <.skeleton_box width="70%" height="14px" />
          <.skeleton_box width="55%" height="14px" />
        </div>
        <%= if is_map(@log) and @log.lines != [] do %>
          <div :for={line <- @log.lines} data-part="line">
            <span data-part="number">{line.number}</span><span data-part="text">{text(
              line.text,
              @search
            )}</span>
          </div>
        <% else %>
          <p :if={@log != :loading or @target.log_bytes == 0} data-part="empty">
            {empty_message(@log, @search, @target, @targets, List.first(@route))}
          </p>
        <% end %>
      </div>
    </.card_section>
    """
  end

  # Where it ran, and the triggers that asked for it.
  defp origin(%{job: job, requested_by: requested_by}) do
    triggers = requested_by |> Enum.map(& &1.trigger) |> Enum.uniq() |> Enum.join(", ")
    system = Steps.system(job)

    if triggers == "",
      do: system,
      else: dgettext("dashboard_checks", "%{system} · Started by %{triggers}", system: system, triggers: triggers)
  end

  defp full_log_label(_job, [_]), do: dgettext("dashboard_checks", "Full log")
  defp full_log_label(job, _logs), do: dgettext("dashboard_checks", "Full log of %{command}", command: Job.name(job))

  defp crumbs(route) when length(route) <= @max_crumbs, do: route
  defp crumbs([first | rest]), do: [first, length(rest) - 2 | Enum.take(rest, -2)]

  defp count(%{total: total}, ""), do: dngettext("dashboard_checks", "%{count} line", "%{count} lines", total)

  defp count(%{matches: matches, total: total}, _search),
    do: dgettext("dashboard_checks", "%{matches} of %{total} lines", matches: matches, total: total)

  defp notice(log, target) do
    cond do
      log == :members_only ->
        nil

      target.log_bytes >= Logs.max_target_bytes() ->
        dgettext("dashboard_checks", "This target printed too much to keep. The full log has the rest.")

      is_map(log) and log.truncated? ->
        dgettext(
          "dashboard_checks",
          "This log is long, so only its end is shown and searched. The full log has all of it."
        )

      is_map(log) and log.matches > length(log.lines) ->
        dngettext(
          "dashboard_checks",
          "Showing the last %{count} line.",
          "Showing the last %{count} lines.",
          length(log.lines)
        )

      true ->
        nil
    end
  end

  # A match is marked in the line without its colors, which could start or end
  # inside it.
  defp text(line, ""), do: LogFormatter.render_message(line)

  defp text(line, search) do
    ~r/#{Regex.escape(search)}/iu
    |> Regex.split(Logs.plain(line), include_captures: true)
    |> Enum.with_index()
    |> Enum.map(fn {part, index} ->
      escaped = part |> Phoenix.HTML.html_escape() |> Phoenix.HTML.safe_to_string()
      if rem(index, 2) == 1, do: ["<mark>", escaped, "</mark>"], else: escaped
    end)
    |> Phoenix.HTML.raw()
  end

  defp empty_message(:failed, _search, _target, _targets, _requested),
    do: dgettext("dashboard_checks", "The log couldn't be loaded. Close it and open it again to retry.")

  defp empty_message(:members_only, _search, %{log_bytes: bytes}, _targets, _requested) when bytes > 0,
    do: dgettext("dashboard_checks", "Only members of the organization can read logs.")

  defp empty_message(%{total: total}, search, _target, _targets, _requested) when total > 0 and search != "",
    do: dgettext("dashboard_checks", "No lines match.")

  defp empty_message(_log, _search, %{note: :waiting, job: job}, _targets, _requested),
    do: CheckGraph.waiting_label(job) <> "."

  defp empty_message(_log, _search, %{note: :preparing}, _targets, _requested),
    do: dgettext("dashboard_checks", "Its machine is getting the repository and its tools ready.")

  # Written by Tuist, in English like the run's own error.
  defp empty_message(_log, _search, %{target: nil, job: %{error: error}}, _targets, _requested) when is_binary(error),
    do: error

  defp empty_message(_log, _search, %{target: nil, job: %{token_id: nil, started_at: %DateTime{}}}, _targets, _requested),
    do:
      dgettext(
        "dashboard_checks",
        "This repository isn't connected to a Tuist project, so only the full log has its output."
      )

  defp empty_message(_log, _search, %{status: :failed, job: %{status: "failed"}, target: target}, _targets, _requested)
       when is_nil(target) or target.status != :failed,
       do: dgettext("dashboard_checks", "Its machine failed outside of this target. The full log says why.")

  defp empty_message(_log, _search, %{status: :cached}, _targets, _requested),
    do: dgettext("dashboard_checks", "Its result came from the cache, so it didn't run this time.")

  defp empty_message(_log, _search, %{status: :queued} = target, targets, _requested) do
    statuses = Map.new(targets, &{&1.target_id, &1.status})

    case Enum.reject(target.deps, &(statuses[&1] in [nil | @done])) do
      [] ->
        dgettext("dashboard_checks", "Waiting for a free CPU.")

      [dep] ->
        dgettext("dashboard_checks", "Waiting for %{target}.", target: CheckGraph.full_name(dep))

      [dep | rest] ->
        dngettext(
          "dashboard_checks",
          "Waiting for %{target} and %{count} more.",
          "Waiting for %{target} and %{count} more.",
          length(rest),
          target: CheckGraph.full_name(dep)
        )
    end
  end

  defp empty_message(_log, _search, %{status: :not_run, started_at: nil} = target, targets, _requested) do
    # Another machine's failure doesn't stop this one.
    case Enum.find(targets, &(&1.status == :failed and &1.job.id == target.job.id)) do
      nil ->
        dgettext("dashboard_checks", "It didn't run, because its machine stopped first.")

      failed ->
        dgettext("dashboard_checks", "It didn't run, because %{target} failed.",
          target: CheckGraph.full_name(failed.target_id)
        )
    end
  end

  defp empty_message(_log, _search, %{status: :running}, _targets, _requested),
    do: dgettext("dashboard_checks", "No output yet.")

  defp empty_message(%{stored?: false}, _search, _target, _targets, _requested),
    do: dgettext("dashboard_checks", "The log is gone. Tuist keeps logs for 90 days.")

  # Struo up to 4.10.0 reports what a dependency prints as the requested target's.
  defp empty_message(_log, _search, %{target_id: id}, targets, requested) do
    if requested != id and Enum.any?(targets, &(&1.target_id == requested and &1.log_bytes > 0)),
      do:
        dgettext("dashboard_checks", "No output was recorded for this target. It may be in the log of %{target}.",
          target: CheckGraph.full_name(requested)
        ),
      else: dgettext("dashboard_checks", "No output was recorded for this target.")
  end
end
