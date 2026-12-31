defmodule TuistWeb.CheckTargets do
  @moduledoc """
  The table of a check run's targets under its graph (`TuistWeb.CheckGraph`).
  The graph groups what doesn't fit; this lists every target, what failed and
  what runs first. Choosing a target opens its log and leaves the table as it
  is. Choosing a group, which has no log, lists its targets.
  """
  use Phoenix.Component
  use Gettext, backend: TuistWeb.Gettext
  use Noora

  alias Noora.Filter
  alias Phoenix.LiveView.JS
  alias Tuist.Checks.Target
  alias TuistWeb.CheckGraph

  @page_size 20
  @statuses [:failed, :running, :passed, :cached, :queued, :not_run]

  @doc """
  The filters of the table, for `Noora.Filter`. `nodes` are what the graph
  draws, and only a graph with groups can be filtered by one.
  """
  def available_filters(nodes) do
    groups = for %{members: [_ | _], target_id: id} <- nodes, do: id

    status = %Filter.Filter{
      id: "status",
      field: :status,
      display_name: dgettext("dashboard_checks", "Status"),
      searchable: false,
      type: :option,
      options: @statuses,
      options_display_names: Map.new(@statuses, &{&1, CheckGraph.status_label(&1)}),
      operator: :==
    }

    group = %Filter.Filter{
      id: "group",
      field: :group,
      display_name: dgettext("dashboard_checks", "Group"),
      type: :option,
      options: groups,
      options_display_names: Map.new(groups, &{&1, CheckGraph.name(&1)}),
      operator: :==
    }

    if groups == [], do: [status], else: [status, group]
  end

  @doc "The targets of one page, and which page it is."
  def list(targets, nodes, opts) do
    filters = Map.new(opts[:filters] || [], &{&1.field, {&1.operator, &1.value}})
    search = String.downcase(opts[:search] || "")

    rows =
      targets
      |> in_group(nodes, filters[:group])
      |> Enum.filter(
        &(status?(&1.status, filters[:status]) and
            String.contains?(String.downcase(CheckGraph.full_name(&1.target_id)), search))
      )
      |> Enum.sort_by(&{rank(&1), &1.target_id})

    page = min(max(opts[:page] || 1, 1), max(ceil(length(rows) / @page_size), 1))

    %{
      rows: Enum.slice(rows, (page - 1) * @page_size, @page_size),
      page: page,
      last_page?: page * @page_size >= length(rows)
    }
  end

  defp in_group(targets, nodes, {operator, id}) when id != nil do
    ids = nodes |> Enum.find(&(&1.target_id == id)) |> Map.fetch!(:members) |> MapSet.new(& &1.target_id)
    Enum.filter(targets, &(&1.target_id in ids == (operator == :==)))
  end

  defp in_group(targets, _nodes, _filter), do: targets

  defp status?(status, {:==, value}) when value != nil, do: status == value
  defp status?(status, {:!=, value}) when value != nil, do: status != value
  defp status?(_status, _filter), do: true

  # What failed, then what runs, then what took longest.
  defp rank(%{status: status} = target),
    do: {Enum.find_index([:failed, :running], &(&1 == status)) || 2, -(Target.duration_ms(target) || 0)}

  attr :id, :string, required: true
  attr :list, :map, required: true, doc: "What `list/3` returns."
  attr :search, :string, required: true
  attr :available_filters, :list, required: true, doc: "What `available_filters/1` returns."
  attr :active_filters, :list, required: true
  attr :now, DateTime, required: true
  attr :path, :any, required: true, doc: "The page's path with these params changed; nil removes one."

  def check_targets(assigns) do
    ~H"""
    <div id={@id} class="check-targets">
      <div data-part="filters">
        <.form
          for={%{}}
          id={"#{@id}-search-form"}
          phx-change="search_targets"
          phx-submit="search_targets"
        >
          <.text_input
            type="search"
            id={"#{@id}-search"}
            name="search"
            placeholder={dgettext("dashboard_checks", "Search targets...")}
            show_suffix={false}
            data-part="search"
            value={@search}
            phx-debounce="200"
          />
        </.form>
        <.filter_dropdown
          id={"#{@id}-filter-dropdown"}
          label={dgettext("dashboard_checks", "Filter")}
          all_used_label={dgettext("dashboard_checks", "All filters in use")}
          available_filters={@available_filters}
          active_filters={@active_filters}
        />
      </div>
      <div :if={@active_filters != []} data-part="active-filters">
        <.active_filter :for={filter <- @active_filters} filter={filter} />
        <.clear_filters
          active_filters={@active_filters}
          label={dgettext("dashboard_checks", "Clear filters")}
        />
      </div>
      <.table
        :if={@list.rows != []}
        id={"#{@id}-table"}
        rows={@list.rows}
        row_key={&"#{@id}-row-#{CheckGraph.digest(&1.target_id)}"}
        row_click={&["phx-click": JS.patch(@path.(%{"target" => &1.target_id}))]}
      >
        <:col :let={row} label={dgettext("dashboard_checks", "Target")}>
          <.text_and_description_cell
            :if={CheckGraph.location(row.target_id)}
            label={CheckGraph.name(row.target_id)}
            description={CheckGraph.location(row.target_id)}
          />
          <.text_cell
            :if={!CheckGraph.location(row.target_id)}
            label={CheckGraph.name(row.target_id)}
          />
        </:col>
        <:col :let={row} label={dgettext("dashboard_checks", "Kind")}>
          <.text_cell label={row.kind || "—"} />
        </:col>
        <:col :let={row} label={dgettext("dashboard_checks", "Status")}>
          <.status_badge_cell
            label={CheckGraph.status_label(row.status)}
            status={badge_status(row.status)}
          />
        </:col>
        <:col :let={row} label={dgettext("dashboard_checks", "Duration")}>
          <.text_cell label={CheckGraph.duration(row, @now) || "—"} icon="history" />
        </:col>
      </.table>
      <span :if={@list.rows == []} data-part="no-targets">
        {dgettext("dashboard_checks", "No targets match the current search or filters")}
      </span>
      <div :if={@list.page > 1 or not @list.last_page?} data-part="pagination">
        <.button
          variant="secondary"
          label={dgettext("dashboard_checks", "Prev")}
          disabled={@list.page <= 1}
          patch={@path.(%{"page" => max(1, @list.page - 1)})}
        >
          <:icon_left><.chevron_left /></:icon_left>
        </.button>
        <.button
          variant="secondary"
          label={dgettext("dashboard_checks", "Next")}
          disabled={@list.last_page?}
          patch={@path.(%{"page" => @list.page + 1})}
        >
          <:icon_right><.chevron_right /></:icon_right>
        </.button>
      </div>
    </div>
    """
  end

  defp badge_status(status) when status in [:passed, :cached], do: "success"
  defp badge_status(:failed), do: "error"
  defp badge_status(:running), do: "in_progress"
  defp badge_status(_status), do: "disabled"
end
