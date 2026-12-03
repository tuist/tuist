defmodule TuistWeb.PrebuildsLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.Components.Skeleton
  import TuistWeb.PercentileDropdownWidget
  import TuistWeb.Widget

  alias Tuist.Authorization
  alias Tuist.Sandboxes.Analytics
  alias Tuist.Sandboxes.Query
  alias Tuist.Sandboxes.RepositorySetups
  alias Tuist.Utilities.DateFormatter
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.Helpers.DatePicker
  alias TuistWeb.SandboxesLive
  alias TuistWeb.Utilities.Query, as: URLQuery

  @refresh_interval 5_000
  @widgets ["builds", "build_duration", "ready_from_snapshot", "ready_without_snapshot"]

  @impl true
  def mount(_params, _session, socket) do
    authorize!(socket)
    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_interval)
    {:ok, assign(socket, head_title: dgettext("dashboard_sandboxes", "Prebuilds"))}
  end

  @impl true
  def handle_params(params, uri, %{assigns: %{selected_account: account}} = socket) do
    page =
      case Integer.parse(params["page"] || "1") do
        {page, ""} when page in 1..100_000 -> page
        _ -> 1
      end

    socket = socket |> assign(page: page, build_id: params["prebuild_id"], uri: URI.parse(uri)) |> load()

    if params["prebuild_id"] do
      {:noreply, socket}
    else
      %{preset: preset, period: {start_datetime, end_datetime} = period} =
        DatePicker.date_picker_params(params, "analytics")

      {:noreply,
       socket
       |> assign(
         analytics_preset: preset,
         analytics_period: period,
         analytics_trend_label: SandboxesLive.trend_label(preset),
         analytics_selected_widget: if(params["widget"] in @widgets, do: params["widget"], else: "builds"),
         build_duration_percentile: params["build-duration"] || "p50",
         from_snapshot_percentile: params["from-snapshot"] || "p50",
         without_snapshot_percentile: params["without-snapshot"] || "p50"
       )
       |> assign_async(:analytics, fn ->
         {:ok,
          %{
            analytics: Analytics.prebuilds(account.id, start_datetime: start_datetime, end_datetime: end_datetime)
          }}
       end)}
    end
  end

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_interval)
    {:noreply, load(socket)}
  end

  @impl true
  def handle_event("select_widget", %{"widget" => widget}, socket),
    do: {:noreply, patch_with_param(socket, "widget", widget)}

  def handle_event("select_build_duration_percentile", %{"type" => type}, socket),
    do: {:noreply, patch_with_param(socket, "build-duration", type)}

  def handle_event("select_from_snapshot_percentile", %{"type" => type}, socket),
    do: {:noreply, patch_with_param(socket, "from-snapshot", type)}

  def handle_event("select_without_snapshot_percentile", %{"type" => type}, socket),
    do: {:noreply, patch_with_param(socket, "without-snapshot", type)}

  def handle_event(
        "analytics_period_changed",
        %{"value" => %{"start" => start_date, "end" => end_date}, "preset" => preset},
        socket
      ) do
    query =
      if preset == "custom" do
        socket.assigns.uri.query
        |> URLQuery.put("analytics-date-range", "custom")
        |> URLQuery.put("analytics-start-date", start_date)
        |> URLQuery.put("analytics-end-date", end_date)
      else
        URLQuery.put(socket.assigns.uri.query, "analytics-date-range", preset)
      end

    {:noreply, push_patch(socket, to: "/#{socket.assigns.selected_account.name}/sandboxes/prebuilds?#{query}")}
  end

  defp patch_with_param(socket, key, value) do
    query = URLQuery.put(socket.assigns.uri.query, key, value)
    push_patch(socket, to: "/#{socket.assigns.selected_account.name}/sandboxes/prebuilds?#{query}")
  end

  defp authorize!(socket) do
    %{selected_account: account, current_user: user} = socket.assigns
    SandboxesLive.ensure_available!(user, account)
    if Authorization.authorize(:account_update, user, account) != :ok, do: raise(NotFoundError)
  end

  defp load(socket) do
    authorize!(socket)
    account = socket.assigns.selected_account

    if id = socket.assigns.build_id do
      case Query.run(:show_prebuild, account, %{"prebuild_id" => id}) do
        {:ok, build} -> assign(socket, build: build)
        {:error, _} -> raise NotFoundError
      end
    else
      {:ok, page} = Query.run(:list_prebuilds, account, %{"page" => socket.assigns.page})

      assign(socket,
        builds: page.prebuilds,
        pagination: page.pagination_metadata,
        build: nil,
        repositories: RepositorySetups.overview(account)
      )
    end
  end

  def state_color("ready"), do: "success"
  def state_color("failed"), do: "destructive"
  def state_color("building"), do: "warning"
  def state_color(_), do: "neutral"

  def state_label("ready"), do: dgettext("dashboard_sandboxes", "Ready")
  def state_label("failed"), do: dgettext("dashboard_sandboxes", "Failed")
  def state_label("building"), do: dgettext("dashboard_sandboxes", "Building")
  def state_label(_), do: dgettext("dashboard_sandboxes", "Cancelled")

  def duration(%{started_at: nil}), do: "—"

  def duration(build) do
    DateFormatter.format_duration_from_milliseconds(
      DateTime.diff(build.finished_at || DateTime.utc_now(), build.started_at, :millisecond)
    )
  end

  def relative(nil), do: "—"
  def relative(datetime), do: DateFormatter.from_now(datetime)

  def schedule_label(nil), do: dgettext("dashboard_sandboxes", "Off")
  def schedule_label(6), do: dgettext("dashboard_sandboxes", "Every 6 hours")
  def schedule_label(24), do: dgettext("dashboard_sandboxes", "Daily")
  def schedule_label(168), do: dgettext("dashboard_sandboxes", "Weekly")

  def platform_label("darwin"), do: "macOS"
  def platform_label(_), do: "Linux"

  def builds_series(analytics) do
    for {name, values, color} <- [
          {dgettext("dashboard_sandboxes", "Ready"), analytics.builds.ready_values, "var:noora-chart-primary"},
          {dgettext("dashboard_sandboxes", "Failed"), analytics.builds.failed_values, "var:noora-chart-destructive"}
        ] do
      %{
        color: color,
        data: analytics.dates |> Enum.zip(values) |> Enum.map(&Tuple.to_list/1),
        name: name,
        type: "bar",
        stack: "builds"
      }
    end
  end
end
