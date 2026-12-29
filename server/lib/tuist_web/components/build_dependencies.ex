defmodule TuistWeb.Components.BuildDependencies do
  @moduledoc false
  use TuistWeb, :html
  use Noora

  alias Tuist.Dependencies.Health

  @page_size 50

  def assign_snapshot(socket, system, build) do
    id = if system == "bazel", do: build.invocation_id, else: build.id

    time =
      case build.started_at do
        %NaiveDateTime{} = started_at -> DateTime.from_naive!(started_at, "Etc/UTC")
        started_at -> started_at
      end

    assign(socket, :dependency_snapshot, Health.snapshot(build.project_id, system, to_string(id), time))
  end

  attr :snapshot, :map, required: true
  attr :query, :string, required: true

  def overview(assigns) do
    params = URI.decode_query(assigns.query || "")

    assigns =
      assign(assigns,
        params: Map.drop(params, ["dependencies", "dependency-page"]),
        filter: params["dependencies"],
        page: params["dependency-page"]
      )

    ~H"""
    <.dependency_summary
      summary={@snapshot.summary}
      path={patch(@params, "all")}
      outdated_path={patch(@params, "outdated")}
      affected_path={patch(@params, "known")}
    />
    <.inventory
      :if={@filter in ["all", "outdated", "known"]}
      rows={@snapshot.rows}
      filter={@filter}
      params={@params}
      page={@page}
    />
    """
  end

  defp patch(params, filter), do: "?" <> URI.encode_query(Map.put(params, "dependencies", filter))

  defp inventory(assigns) do
    {rows, title} =
      case assigns.filter do
        "all" ->
          {assigns.rows, dgettext("dashboard_projects", "Build dependencies")}

        "outdated" ->
          {Enum.filter(assigns.rows, &(&1.update_kind in ["major", "minor", "patch"])),
           dgettext("dashboard_projects", "Outdated dependencies")}

        "known" ->
          {Enum.filter(assigns.rows, &(&1.advisories != [])), dgettext("dashboard_projects", "Known vulnerabilities")}
      end

    pages = max(1, Integer.ceil_div(length(rows), @page_size))

    page =
      case Integer.parse(String.slice(assigns.page || "", 0, 8)) do
        {value, ""} when value > 0 -> min(value, pages)
        _ -> 1
      end

    offset = (page - 1) * @page_size
    rows = rows |> Enum.slice(offset, @page_size) |> Enum.with_index(offset)
    assigns = assign(assigns, title: title, rows: rows, page: page, pages: pages)

    ~H"""
    <.card id="dependency-inventory" icon="package" title={@title}>
      <:actions>
        <.link_button
          patch={"?" <> URI.encode_query(@params)}
          label={dgettext("dashboard_projects", "Hide details")}
        />
      </:actions>
      <.card_section data-part="build-dependencies-section">
        <.hint_text
          :if={@rows == []}
          label={dgettext("dashboard_projects", "No dependencies match your search or filters")}
        />
        <.table
          :if={@rows != []}
          id="build-dependencies-table"
          rows={@rows}
          row_key={fn {_, index} -> "dependency-#{@filter}-#{index}" end}
          row_expandable={fn {row, _} -> row.advisories != [] end}
          expand_label={dgettext("dashboard_projects", "Toggle dependency details")}
        >
          <:col :let={{row, _}} label={dgettext("dashboard_projects", "Dependency")}>
            <.text_and_description_cell label={row.name} description={row.namespace} />
          </:col>
          <:col :let={{row, _}} label={dgettext("dashboard_projects", "Version")}>
            <.text_and_description_cell
              label={
                if row.version == "",
                  do: dgettext("dashboard_projects", "Unversioned"),
                  else: row.version
              }
              description={row.revision}
              title={row.revision}
            />
          </:col>
          <:col :let={{row, _}} label={dgettext("dashboard_projects", "Latest at build time")}>
            <.latest_cell dependency={row} />
          </:col>
          <:col :let={{row, _}} label={dgettext("dashboard_projects", "Vulnerabilities")}>
            <.badge_cell
              label={scan_label(row)}
              color={if row.advisories == [], do: "neutral", else: "destructive"}
              style="light-fill"
            />
          </:col>
          <:expanded_content :let={{row, _}}>
            <div data-part="dependency-details"><.advisories advisories={row.advisories} /></div>
          </:expanded_content>
        </.table>
        <.pagination_group
          :if={@pages > 1}
          current_page={@page}
          number_of_pages={@pages}
          page_patch={&patch(Map.put(@params, "dependency-page", &1), @filter)}
        />
      </.card_section>
    </.card>
    """
  end

  defp scan_label(%{advisories: [_ | _]}), do: dgettext("dashboard_projects", "Known vulnerabilities")
  defp scan_label(%{scanned: true}), do: dgettext("dashboard_projects", "No known matches")
  defp scan_label(_), do: dgettext("dashboard_projects", "Not checked")

  attr :summary, :map, required: true
  attr :path, :string, required: true
  attr :outdated_path, :string, required: true
  attr :affected_path, :string, required: true

  def dependency_summary(assigns) do
    %{major: major, minor: minor, patch: patch} = assigns.summary
    assigns = assign(assigns, :outdated, major + minor + patch)

    ~H"""
    <.card
      id="dependency-summary"
      icon="package"
      title={dgettext("dashboard_projects", "Dependencies")}
    >
      <.card_section data-part="build-details-section">
        <div data-part="metadata-grid">
          <div data-part="metadata-row">
            <div data-part="metadata">
              <div data-part="title">{dgettext("dashboard_projects", "Reported dependencies")}</div>
              <.link patch={@path} data-part="label">{format_number(@summary.total)}
              <.chevron_right /></.link>
            </div>
            <div data-part="metadata">
              <div data-part="title">{dgettext("dashboard_projects", "Outdated")}</div>
              <.link
                :if={@summary.checked > 0}
                patch={@outdated_path}
              >
                <.badge
                  size="medium"
                  style="light-fill"
                  color={if @outdated > 0, do: "warning", else: "neutral"}
                  label={
                    dgettext("dashboard_projects", "%{count} of %{total}",
                      count: @outdated,
                      total: @summary.checked
                    )
                  }
                />
              </.link>
              <span :if={@summary.checked == 0} data-part="label">{dgettext(
                "dashboard_projects",
                "Not checked"
              )}</span>
            </div>
            <div data-part="metadata">
              <div data-part="title">{dgettext("dashboard_projects", "Updates available")}</div>
              <span data-part="label">{if @summary.checked > 0,
                do:
                  dgettext("dashboard_projects", "%{major} major · %{minor} minor · %{patch} patch",
                    major: @summary.major,
                    minor: @summary.minor,
                    patch: @summary.patch
                  ),
                else: "–"}</span>
            </div>
            <div data-part="metadata">
              <div data-part="title">{dgettext("dashboard_projects", "Known vulnerabilities")}</div>
              <.link
                :if={@summary.affected > 0}
                patch={@affected_path}
              >
                <.badge
                  size="medium"
                  style="light-fill"
                  color="destructive"
                  label={
                    dngettext(
                      "dashboard_projects",
                      "1 affected dependency",
                      "%{count} affected dependencies",
                      @summary.affected
                    )
                  }
                />
              </.link>
              <span :if={@summary.affected == 0} data-part="label">{if @summary.scanned == 0,
                do: dgettext("dashboard_projects", "Not checked"),
                else:
                  dgettext("dashboard_projects", "None in %{count} scanned", count: @summary.scanned)}</span>
            </div>
          </div>
        </div>
      </.card_section>
    </.card>
    """
  end

  def update_label("major"), do: dgettext("dashboard_projects", "Major update")
  def update_label("minor"), do: dgettext("dashboard_projects", "Minor update")
  def update_label("patch"), do: dgettext("dashboard_projects", "Patch update")
  def update_label("current"), do: dgettext("dashboard_projects", "Up to date")
  def update_label(_), do: dgettext("dashboard_projects", "Unknown")

  attr :dependency, :map, required: true

  def latest_cell(assigns) do
    ~H"""
    <.text_and_description_cell
      :if={@dependency.latest_version}
      label={@dependency.latest_version}
      description={update_label(@dependency.update_kind)}
    />
    <.text_cell
      :if={!@dependency.latest_version}
      label={dgettext("dashboard_projects", "Unknown")}
    />
    """
  end

  attr :advisories, :list, required: true

  def advisories(assigns) do
    ~H"""
    <.hint_text label={dgettext("dashboard_projects", "OSV matches do not establish exploitability.")} />
    <.alert
      :for={advisory <- @advisories}
      title={advisory["id"]}
      description={advisory["summary"]}
      status="default"
      type="secondary"
      size="large"
      show_icon={false}
    >
      <:action>
        <.link_button
          label={dgettext("dashboard_projects", "View on OSV")}
          href={"https://osv.dev/vulnerability/" <> URI.encode(advisory["id"], &URI.char_unreserved?/1)}
          target="_blank"
          rel="noopener noreferrer"
          size="medium"
        >
          <:icon_right><.external_link /></:icon_right>
        </.link_button>
      </:action>
      <div :if={advisory["fixed_versions"] not in [nil, []]}>
        {dgettext("dashboard_projects", "Fixed versions listed by OSV: %{versions}",
          versions: Enum.join(advisory["fixed_versions"], ", ")
        )}
      </div>
    </.alert>
    """
  end
end
