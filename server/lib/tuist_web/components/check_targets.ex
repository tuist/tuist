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

  alias Phoenix.LiveView.JS
  alias Tuist.Checks.Target
  alias TuistWeb.CheckGraph

  @page_size 20
  @statuses [:failed, :running, :passed, :cached, :queued, :not_run]

  def statuses, do: @statuses

  @doc """
  The rows of one page, `%{target:, relation:}`, how many there are in all and
  the node of the graph `focus` names, or nil when it names nothing.
  """
  def list(targets, nodes, node_ids, opts) do
    {node_id, rows} = scope(targets, nodes, node_ids, opts[:focus])
    search = String.downcase(opts[:search] || "")

    rows =
      rows
      |> Enum.filter(fn %{target: target} ->
        (is_nil(opts[:status]) or target.status == opts[:status]) and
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
  attr :focus, :string, default: nil
  attr :search, :string, required: true
  attr :status, :atom, default: nil
  attr :now, DateTime, required: true
  attr :path, :any, required: true, doc: "The page's path with these params changed; nil removes one."

  def check_targets(assigns) do
    assigns = assign(assigns, :statuses, @statuses)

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
        <.dropdown
          id={"#{@id}-status"}
          label={
            if @status,
              do: CheckGraph.status_label(@status),
              else: dgettext("dashboard_checks", "Any")
          }
          secondary_text={dgettext("dashboard_checks", "Status:")}
        >
          <.menu_item
            value="any"
            label={dgettext("dashboard_checks", "Any")}
            patch={@path.(%{"status" => nil, "page" => nil})}
            selected={is_nil(@status)}
          />
          <.menu_item
            :for={status <- @statuses}
            value={to_string(status)}
            label={CheckGraph.status_label(status)}
            patch={@path.(%{"status" => status, "page" => nil})}
            selected={@status == status}
          />
        </.dropdown>
        <.button
          :if={@list.node_id}
          id={"#{@id}-clear"}
          variant="secondary"
          label={CheckGraph.name(@focus)}
          patch={@path.(%{"target" => "", "page" => nil})}
          title={dgettext("dashboard_checks", "Show all targets")}
        >
          <:icon_right><.close /></:icon_right>
        </.button>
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
                  "status" => nil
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
