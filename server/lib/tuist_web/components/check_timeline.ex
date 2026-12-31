defmodule TuistWeb.CheckTimeline do
  @moduledoc """
  When each target of a check run ran, one row per target that has started, so
  a reader sees what ran at once and what held the run up. `TuistWeb.CheckGraph`
  shows what waits for what.

  A row holds its times and the container how long the run has taken. The CSS turns
  them into positions, so a running page only gets one new number each second.
  """
  use Phoenix.Component
  use Gettext, backend: TuistWeb.Gettext
  use Noora

  import TuistWeb.CheckGraph, only: [target_icon: 1]

  alias Tuist.Utilities.DateFormatter
  alias TuistWeb.CheckGraph

  @hour 3_600_000
  @tick_steps [1, 2, 5, 10, 20, 50, 100, 200, 500] ++
                Enum.map([1, 2, 5, 10, 15, 30, 60, 120, 300, 600, 900, 1_800, 3_600], &(&1 * 1_000))

  attr :id, :string, required: true
  attr :targets, :list, required: true, doc: "Every target, from `TuistWeb.CheckGraph.Steps`."
  attr :selected, :string, default: nil, doc: "The ID of the target whose log is open."
  attr :focus, :string, default: nil, doc: "The ID the reader chose, which choosing it again clears."
  attr :now, DateTime, required: true
  attr :path, :any, required: true, doc: "The page's path with these params changed; nil removes one."

  def check_timeline(assigns) do
    assigns = assign(assigns, build(assigns.targets, assigns.now))

    ~H"""
    <div
      id={@id}
      class="check-timeline"
      phx-hook="CheckTimeline"
      tabindex="0"
      role="region"
      aria-label={dgettext("dashboard_checks", "Target timeline")}
      style={"--total: #{@total}; --label-length: #{@label_length}"}
    >
      <div data-part="axis" aria-hidden="true">
        <span></span>
        <div data-part="ticks">
          <span :for={tick <- @ticks} style={"left: calc(#{tick} / var(--total) * 100%)"}>
            {format(tick)}
          </span>
        </div>
      </div>
      <ul data-part="rows">
        <li
          :for={row <- @rows}
          id={"#{@id}-#{CheckGraph.digest(row.target.target_id)}"}
          data-part="row"
          data-target={row.target.target_id}
          data-status={row.target.status}
          data-selected={row.target.target_id == @selected}
          style={"--start: #{row.from}; --end: #{row.to || "var(--total)"}"}
        >
          <.link
            patch={
              @path.(%{
                "target" => if(row.target.target_id == @focus, do: "", else: row.target.target_id)
              })
            }
            aria-label={
              Enum.join(
                [
                  CheckGraph.full_name(row.target.target_id),
                  CheckGraph.status_label(row.target.status)
                ],
                ", "
              )
            }
            aria-current={row.target.target_id == @selected && "true"}
            data-part="row-link"
          ></.link>
          <span data-part="label">
            <span data-part="status-icon"><.target_icon status={row.target.status} /></span>
            <span data-part="name">{CheckGraph.name(row.target.target_id)}</span>
            <span data-part="directory">{CheckGraph.location(row.target.target_id)}</span>
          </span>
          <span data-part="track">
            <span data-part="bar"></span>
            <span data-part="duration">{CheckGraph.duration(row.target, @now)}</span>
          </span>
        </li>
      </ul>
      <p :if={@waiting > 0} data-part="waiting">
        {dngettext(
          "dashboard_checks",
          "%{count} target hasn't run.",
          "%{count} targets haven't run.",
          @waiting
        )}
      </p>
    </div>
    """
  end

  # Times are the runners' clocks, except for what still runs, which ends now.
  defp build(targets, now) do
    # The requested target of a failed run ends without having run.
    started = Enum.filter(targets, &(&1.started_at || (&1.finished_at && &1.status != :not_run)))
    origin = started |> Enum.map(&from/1) |> Enum.min(DateTime, fn -> now end)
    since = fn at -> max(DateTime.diff(at, origin, :millisecond), 0) end

    rows =
      started
      |> Enum.map(&%{target: &1, from: since.(from(&1)), to: &1.finished_at && since.(&1.finished_at)})
      |> Enum.sort_by(&{&1.from, &1.target.target_id})

    last = rows |> Enum.map(&max(&1.from, &1.to || 0)) |> Enum.max(fn -> 0 end)
    running = Enum.any?(targets, &(&1.status == :running))
    # Whole seconds, since it's drawn again each second.
    elapsed = if running, do: div(since.(now), 1_000) * 1_000, else: 0

    total = Enum.max([last, elapsed, 1])

    %{
      rows: rows,
      total: total,
      ticks: ticks(total),
      label_length: started |> Enum.map(&String.length(CheckGraph.full_name(&1.target_id))) |> Enum.max(fn -> 0 end),
      waiting: length(targets) - length(started)
    }
  end

  # Round times, five or fewer after the first.
  defp ticks(total) do
    step = Enum.find(@tick_steps, &(&1 * 5 >= total)) || ceil(total / 5 / @hour) * @hour
    Enum.to_list(0..total//step)
  end

  # A target found in the cache can finish without having started anything.
  defp from(target), do: target.started_at || target.finished_at

  defp format(0), do: "0s"
  defp format(ms), do: DateFormatter.format_duration_from_milliseconds(ms, fractional_seconds: rem(ms, 1_000) != 0)
end
