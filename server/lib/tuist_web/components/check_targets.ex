defmodule TuistWeb.CheckTargets do
  @moduledoc """
  The table of a check job's targets under its graph (`TuistWeb.CheckGraph`).
  The graph groups what doesn't fit; this lists every target, what failed and
  what runs first. Choosing a group lists its targets, and choosing a target
  lists it with what it waits for and what waits for it, so a reader can walk a
  graph too large to draw.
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
  draws. A target it doesn't draw is only an option while `focus` names it.
  """
  def available_filters(nodes, focus) do
    ids = Enum.uniq(Enum.map(nodes, & &1.target_id) ++ if(focus in [nil, ""], do: [], else: [focus]))

    [
      %Filter.Filter{
        id: "status",
        field: :status,
        display_name: dgettext("dashboard_checks", "Status"),
        searchable: false,
        type: :option,
        options: @statuses,
        options_display_names: Map.new(@statuses, &{&1, CheckGraph.status_label(&1)}),
        operator: :==
      },
      %Filter.Filter{
        id: "target",
        field: :target,
        display_name: dgettext("dashboard_checks", "Related to"),
        type: :option,
        options: ids,
        options_display_names: Map.new(ids, &{&1, target_label(&1)}),
        operator: :==
      }
    ]
  end

  # Targets of different directories often share a name.
  defp target_label("generated:" <> _ = id), do: CheckGraph.name(id)
  defp target_label("folder:" <> _ = id), do: CheckGraph.name(id)
  defp target_label(id), do: id

  @doc """
  The rows of one page, `%{target:, relation:}`, how many there are in all and
  the node of the graph `focus` names, or nil when it names nothing.
  """
  def list(targets, nodes, node_ids, opts) do
    filters = Map.new(opts[:filters] || [], &{&1.field, {&1.operator, &1.value}})
    {node_id, rows} = scope(targets, nodes, node_ids, opts[:focus])

    rows =
      if match?({:!=, _}, filters[:target]) and node_id, do: rows(targets -- Enum.map(rows, & &1.target), nil), else: rows

    search = String.downcase(opts[:search] || "")

    rows =
      rows
      |> Enum.filter(fn %{target: target} ->
        status?(target.status, filters[:status]) and
          String.contains?(String.downcase(target.target_id), search)
      end)
      |> Enum.sort_by(&{relation_rank(&1.relation), rank(&1.target), &1.target.target_id})

    page = min(max(opts[:page] || 1, 1), max(ceil(length(rows) / @page_size), 1))

    %{
      node_id: node_id,
      rows: Enum.slice(rows, (page - 1) * @page_size, @page_size),
      total: length(rows),
      page: page,
      last_page?: page * @page_size >= length(rows)
    }
  end

  defp status?(status, {:==, value}) when value != nil, do: status == value
  defp status?(status, {:!=, value}) when value != nil, do: status != value
  defp status?(_status, _filter), do: true

  defp scope(targets, nodes, node_ids, focus) do
    group = Enum.find(nodes, &(&1.target_id == focus and &1.members != nil))
    target = Enum.find(targets, &(&1.target_id == focus))

    cond do
      group -> {focus, rows(group.members, nil)}
      target -> {node_ids[focus], around(targets, target)}
      true -> {nil, rows(targets, nil)}
    end
  end

  defp around(targets, target) do
    deps = MapSet.new(target.deps)

    rows([target], :chosen) ++
      rows(Enum.filter(targets, &(&1.target_id in deps)), :waits_for) ++
      rows(Enum.filter(targets, &(target.target_id in &1.deps)), :needed_by)
  end

  defp rows(targets, relation), do: Enum.map(targets, &%{target: &1, relation: relation})

  defp relation_rank(relation), do: Enum.find_index([nil, :chosen, :needed_by, :waits_for], &(&1 == relation))

  # What failed, then what runs, then what took longest.
  defp rank(%{status: status} = target),
    do: {Enum.find_index([:failed, :running], &(&1 == status)) || 2, -(Target.duration_ms(target) || 0)}

  attr :id, :string, required: true
  attr :list, :map, required: true, doc: "What `list/4` returns."
  attr :search, :string, required: true
  attr :available_filters, :list, required: true, doc: "What `available_filters/2` returns."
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
        row_key={&"#{@id}-row-#{CheckGraph.digest(&1.target.target_id)}"}
        row_click={
          &[
            "phx-click":
              JS.patch(
                @path.(%{
                  "target" => &1.target.target_id,
                  "page" => nil,
                  "search" => nil,
                  "filter_status_op" => nil,
                  "filter_status_val" => nil
                })
              )
          ]
        }
      >
        <:col :let={row} label={dgettext("dashboard_checks", "Target")}>
          <.text_and_description_cell
            :if={CheckGraph.directory(row.target.target_id)}
            label={CheckGraph.name(row.target.target_id)}
            description={CheckGraph.directory(row.target.target_id)}
          />
          <.text_cell :if={!CheckGraph.directory(row.target.target_id)} label={row.target.target_id} />
        </:col>
        <:col
          :let={row}
          :if={Enum.any?(@list.rows, & &1.relation)}
          label={dgettext("dashboard_checks", "Relation")}
        >
          <.text_cell label={relation_label(row.relation)} />
        </:col>
        <:col :let={row} label={dgettext("dashboard_checks", "Kind")}>
          <.text_cell label={row.target.kind || "—"} />
        </:col>
        <:col :let={row} label={dgettext("dashboard_checks", "Status")}>
          <.status_badge_cell
            label={CheckGraph.status_label(row.target.status)}
            status={badge_status(row.target.status)}
          />
        </:col>
        <:col :let={row} label={dgettext("dashboard_checks", "Duration")}>
          <.text_cell label={CheckGraph.duration(row.target, @now) || "—"} icon="history" />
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

  defp relation_label(:chosen), do: dgettext("dashboard_checks", "Selected")
  defp relation_label(:waits_for), do: dgettext("dashboard_checks", "Dependency")
  defp relation_label(:needed_by), do: dgettext("dashboard_checks", "Dependent")
  defp relation_label(nil), do: nil

  @doc "The `Noora` badge status of a target's status."
  def badge_status(status) when status in [:passed, :cached], do: "success"
  def badge_status(:failed), do: "error"
  def badge_status(:running), do: "in_progress"
  def badge_status(_status), do: "disabled"
end
