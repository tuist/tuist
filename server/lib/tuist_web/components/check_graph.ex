defmodule TuistWeb.CheckGraph do
  @moduledoc """
  Draws the targets of a check run as a graph that fills in while Struo runs
  them. `TuistWeb.CheckGraph.Steps` makes one graph of what its machines report. `TuistWeb.CheckGraph.Groups` decides what it
  draws of a large one. The page passes new nodes as they change; this only
  renders them, so every state is in the markup and the motion is
  CSS. The `CheckGraph` hook adds scrolling to the work and highlighting what a
  target depends on.
  """
  use Phoenix.Component
  use Gettext, backend: TuistWeb.Gettext
  use Noora

  alias Tuist.Checks.Target
  alias Tuist.Utilities.DateFormatter
  alias TuistWeb.CheckGraph.Layout
  alias TuistWeb.CheckGraph.Steps

  @done [:passed, :cached]

  @doc """
  A job's targets with the status to show. `finished` says whether the job ended,
  so that nothing still runs.
  """
  def resolve(targets, finished) do
    blocked = blocked(targets)
    Enum.map(targets, &%{&1 | status: status(&1, finished, blocked)})
  end

  attr :targets, :list, required: true, doc: "Every target, from `TuistWeb.CheckGraph.Steps`."

  @doc "How many targets have each status, as a bar and in numbers."
  def check_summary(assigns) do
    assigns = assign(assigns, :counts, Enum.frequencies_by(assigns.targets, & &1.status))

    ~H"""
    <div class="check-summary">
      <div data-part="bar" aria-hidden="true">
        <span
          :for={status <- summary_statuses()}
          :if={@counts[status]}
          data-status={status}
          style={"flex-grow: #{@counts[status]}"}
        ></span>
      </div>
      <ul data-part="legend">
        <li :for={status <- summary_statuses()} :if={@counts[status]} data-status={status}>
          <span data-part="dot"></span>
          <span data-part="count">{@counts[status]}</span>
          {status_label(status)}
        </li>
      </ul>
    </div>
    """
  end

  attr :id, :string, required: true
  attr :nodes, :list, required: true, doc: "What to draw, from `TuistWeb.CheckGraph.Groups`."
  attr :selected, :string, default: nil, doc: "The ID of the chosen node."
  attr :focus, :string, default: nil, doc: "The ID of the target the reader chose, which choosing it again clears."
  attr :group, :string, default: nil, doc: "The ID of the group the table lists, which choosing it again clears."
  attr :now, DateTime, required: true
  attr :path, :any, required: true, doc: "The page's path with these params changed; nil removes one."

  def check_graph(assigns) do
    assigns =
      assign(assigns,
        layout: Layout.build(assigns.nodes),
        statuses: Map.new(assigns.nodes, &{&1.target_id, &1.status})
      )

    ~H"""
    <div id={@id} class="check-graph" phx-hook="CheckGraph">
      <div
        data-part="viewport"
        tabindex="0"
        role="region"
        aria-label={dgettext("dashboard_checks", "Target graph")}
      >
        <div data-part="canvas" style={"width: #{@layout.width}px; height: #{@layout.height}px"}>
          <svg
            width={@layout.width}
            height={@layout.height}
            viewBox={"0 0 #{@layout.width} #{@layout.height}"}
            aria-hidden="true"
          >
            <path
              :for={edge <- @layout.edges}
              id={dom_id(@id, "edge", [edge.from, 0, edge.to])}
              d={edge.path}
              data-from={edge.from}
              data-to={edge.to}
              data-status={edge_status(@statuses[edge.from], @statuses[edge.to])}
            />
          </svg>
          <ul data-part="nodes">
            <li
              :for={%{target: target} = node <- @layout.nodes}
              id={dom_id(@id, "node", target.target_id)}
              data-part="node"
              data-target={target.target_id}
              data-status={target.status}
              style={"left: #{node.x}px; top: #{node.y}px"}
              data-group={target.members != nil}
              data-selected={target.target_id == @selected}
              title={title(target)}
            >
              <.link
                patch={@path.(choose(target, @focus, @group))}
                aria-label={name(target.target_id)}
                aria-current={target.target_id == @selected && "true"}
                data-part="node-link"
              ></.link>
              <span data-part="status-icon"><.target_icon status={target.status} /></span>
              <span data-part="text">
                <span data-part="name">{name(target.target_id)}</span>
                <span data-part="description">{description(target)}</span>
              </span>
              <span :if={duration = duration(target, @now)} data-part="duration">{duration}</span>
              <span data-part="visually-hidden">{status_label(target.status)}</span>
              <span :if={target.members} data-part="progress" aria-hidden="true">
                <span
                  :for={{status, count} <- progress(target.members)}
                  data-status={status}
                  style={"flex-grow: #{count}"}
                ></span>
              </span>
            </li>
          </ul>
        </div>
      </div>
      <p :if={@layout.hidden > 0} data-part="hidden-targets">
        {dgettext(
          "dashboard_checks",
          "This graph is too large to draw whole. The table lists every target."
        )}
      </p>
    </div>
    """
  end

  attr :status, :atom, required: true

  @doc "The icon of a target's status."
  def target_icon(assigns)
  def target_icon(%{status: :passed} = assigns), do: ~H"<.circle_check />"
  def target_icon(%{status: :cached} = assigns), do: ~H"<.database />"
  def target_icon(%{status: :failed} = assigns), do: ~H"<.circle_x />"
  def target_icon(%{status: :not_run} = assigns), do: ~H"<.minus />"
  def target_icon(assigns), do: ~H"<.circle_dashed />"

  # A job that ended leaves behind what it never got to. Struo reports a failed
  # run as a failure of the requested target too, which only waited for the
  # target that broke.
  defp status(%{status: status}, true, _blocked) when status in [:queued, :running], do: :not_run

  defp status(%{status: :failed, target_id: id}, _finished, blocked),
    do: if(MapSet.member?(blocked, id), do: :not_run, else: :failed)

  defp status(%{status: status}, _finished, _blocked), do: status

  # Everything that waits for a failed target, directly or not.
  defp blocked(targets) do
    dependents =
      Enum.group_by(for(target <- targets, dep <- target.deps, do: {dep, target.target_id}), &elem(&1, 0), &elem(&1, 1))

    failed = for %{status: :failed, target_id: id} <- targets, do: id
    failed |> Enum.flat_map(&Map.get(dependents, &1, [])) |> blocked(dependents, MapSet.new())
  end

  defp blocked([], _dependents, seen), do: seen

  defp blocked([id | rest], dependents, seen) do
    if MapSet.member?(seen, id),
      do: blocked(rest, dependents, seen),
      else: blocked(Map.get(dependents, id, []) ++ rest, dependents, MapSet.put(seen, id))
  end

  defp summary_statuses, do: [:failed, :passed, :cached, :running, :queued, :not_run]

  @doc "The label of a target's status."
  def status_label(:queued), do: dgettext("dashboard_checks", "Queued")
  def status_label(:running), do: dgettext("dashboard_checks", "Running")
  def status_label(:cached), do: dgettext("dashboard_checks", "Cached")
  def status_label(:passed), do: dgettext("dashboard_checks", "Passed")
  def status_label(:failed), do: dgettext("dashboard_checks", "Failed")
  def status_label(:not_run), do: dgettext("dashboard_checks", "Didn't finish")

  defp edge_status(from, :running) when from in @done, do: :active
  defp edge_status(from, to) when from in @done and to in [:passed, :cached, :failed], do: :done
  defp edge_status(:failed, _to), do: :failed
  defp edge_status(_from, _to), do: :waiting

  @doc "The name to show for a target or a group of them."
  def name("generated:" <> owner), do: name(owner)
  def name("folder:"), do: dgettext("dashboard_checks", "Other targets")
  def name("folder:" <> folder), do: folder

  def name(id),
    do: if(Steps.affected?(id), do: dgettext("dashboard_checks", "Affected tests"), else: elem(split_id(id), 1))

  @doc "The target's whole ID, without the system a step's has if the run has several."
  def path(id), do: if(Steps.affected?(id), do: name(id), else: id |> Steps.split_system() |> elem(0))

  @doc "The target's whole ID, with its system if the run has several."
  def full_name(id) do
    case Steps.split_system(id) do
      {_id, nil} -> path(id)
      {_id, system} -> "#{path(id)} (#{system})"
    end
  end

  @doc """
  Where a target is: its system if the run has several, and its directory. nil
  for one of the root of a run with one system.
  """
  def location(id) do
    {_id, system} = Steps.split_system(id)
    directory = if not Steps.affected?(id), do: id |> split_id() |> elem(0)

    case Enum.reject([system, directory], &(&1 in [nil, ""])) do
      [] -> nil
      parts -> Enum.join(parts, " · ")
    end
  end

  # A group has no log, so choosing one lists its targets in the table instead.
  defp choose(%{members: nil, target_id: id}, focus, _group), do: %{"target" => if(id == focus, do: "", else: id)}

  defp choose(%{target_id: id}, _focus, id), do: %{"filter_group_op" => nil, "filter_group_val" => nil, "page" => nil}

  defp choose(%{target_id: id}, _focus, _group),
    do: %{"target" => "", "filter_group_op" => "==", "filter_group_val" => id, "page" => nil}

  defp description(%{members: [_ | _] = members, status: status}) do
    total = length(members)

    case status do
      :failed ->
        failed = Enum.count(members, &(&1.status == :failed))
        dgettext("dashboard_checks", "%{failed} of %{total} failed", failed: failed, total: total)

      status when status in [:running, :not_run] ->
        done = Enum.count(members, &(&1.status in @done))
        dgettext("dashboard_checks", "%{done} of %{total} targets", done: done, total: total)

      _status ->
        dngettext("dashboard_checks", "%{count} target", "%{count} targets", total)
    end
  end

  defp description(%{note: :waiting, job: job}), do: waiting_label(job)
  defp description(%{note: :preparing}), do: dgettext("dashboard_checks", "Preparing its machine")
  defp description(target), do: location(target.target_id) || kind(target.kind)

  @doc "What a target whose job is queued waits for."
  def waiting_label(job) do
    if Steps.macos?(job),
      do: dgettext("dashboard_checks", "Waiting for a Mac"),
      else: dgettext("dashboard_checks", "Waiting for a Linux machine")
  end

  defp progress(members) do
    counts = Enum.frequencies_by(members, & &1.status)
    for status <- summary_statuses(), count = counts[status], do: {status, count}
  end

  # `server/lib/core` and `//server/lib:core` both read as core, in server/lib.
  defp split_id(id) do
    {id, _system} = Steps.split_system(id)

    case Regex.run(~r/\A(.*)[\/:]([^\/:]+)\z/s, id) do
      [_, directory, name] -> {String.trim_leading(directory, "/"), name}
      nil -> {"", id}
    end
  end

  defp kind(kind) when kind in [nil, ""], do: nil
  defp kind(kind), do: kind

  defp title(%{members: [_ | _]} = group), do: "#{name(group.target_id)} · #{description(group)}"

  defp title(target),
    do:
      [full_name(target.target_id), kind(target.kind), status_label(target.status)]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" · ")

  @doc "How long a target ran, or has been running. A group has none, as its targets overlap."
  def duration(target, now)

  def duration(%{status: :running, started_at: %DateTime{} = at}, now) do
    # Whole seconds, since it's drawn again each second.
    seconds = now |> DateTime.diff(at) |> max(0)
    DateFormatter.format_duration_from_milliseconds(max(seconds, 1) * 1_000)
  end

  def duration(%{status: status} = target, _now) when status in [:passed, :failed] do
    if ms = Target.duration_ms(target), do: DateFormatter.format_duration_from_milliseconds(ms)
  end

  def duration(_target, _now), do: nil

  defp dom_id(id, part, value), do: "#{id}-#{part}-#{digest(value)}"

  @doc "Target IDs can hold any character; the DOM needs one it can look up."
  def digest(value), do: :sha |> :crypto.hash(value) |> Base.url_encode64(padding: false)
end
