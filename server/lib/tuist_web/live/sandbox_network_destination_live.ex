defmodule TuistWeb.SandboxNetworkDestinationLive do
  @moduledoc """
  One destination the account's sandboxes reached (`SandboxNetworkLive`), in
  tabs: its attempts by outcome over time, the sandboxes behind them and, for
  a name, the addresses and ports it was connected to, each table 25 rows a
  page.
  """
  use TuistWeb, :live_view
  use Noora

  import Ecto.Query, only: [from: 2]

  alias Tuist.Repo
  alias Tuist.Sandboxes.EgressLog
  alias Tuist.Sandboxes.Sandbox
  alias TuistWeb.SandboxesLive
  alias TuistWeb.SandboxNetworkLive
  alias TuistWeb.Utilities.Query

  @page_size 25

  @impl true
  def mount(
        %{"destination" => destination},
        _session,
        %{assigns: %{selected_account: account, current_user: user}} = socket
      ) do
    SandboxesLive.ensure_available!(user, account)

    {:ok,
     assign(socket,
       destination: destination,
       head_title: "#{destination} · #{dgettext("dashboard_sandboxes", "Network")} · #{account.name} · Tuist"
     )}
  end

  @impl true
  def handle_params(params, uri, %{assigns: %{selected_account: account, destination: destination}} = socket) do
    %{preset: preset, period: period} = SandboxNetworkLive.date_range(params)

    %{sandboxes: sandboxes, connections: connections} =
      EgressLog.destination_detail(account.id, destination, period)

    first_reached = account.id |> EgressLog.first_reached([destination]) |> Map.get(destination)

    names =
      sandbox_names(
        account.id,
        Enum.uniq(Enum.map(sandboxes, & &1.sandbox_id) ++ if(first_reached, do: [first_reached.sandbox_id], else: []))
      )

    chart = EgressLog.attempts_over_time(account.id, period, destination: destination)
    tab = if params["tab"] in ["sandboxes", "connections"], do: params["tab"], else: "overview"
    page = SandboxNetworkLive.parse_page(params["page"])

    rows =
      case tab do
        "sandboxes" -> Enum.map(sandboxes, &Map.put(&1, :name, Map.get(names, &1.sandbox_id)))
        "connections" -> connections
        "overview" -> []
      end

    {:noreply,
     assign(socket,
       uri: URI.parse(uri),
       preset: preset,
       period: period,
       chart: chart,
       first_reached: first_reached && Map.put(first_reached, :name, Map.get(names, first_reached.sandbox_id)),
       has_connections?: connections != [],
       tab: tab,
       page: page,
       rows: rows |> Enum.drop((page - 1) * @page_size) |> Enum.take(@page_size),
       has_next_page?: length(rows) > page * @page_size
     )}
  end

  @impl true
  def handle_event(
        "date_range_changed",
        %{"value" => %{"start" => start_date, "end" => end_date}, "preset" => preset},
        socket
      ) do
    query = SandboxNetworkLive.put_date_range(socket.assigns.uri.query, preset, start_date, end_date)
    {:noreply, push_patch(socket, to: socket.assigns.uri.path <> "?" <> query)}
  end

  @doc "The page's `tab`, back on its first page, in the same date range."
  def tab_patch(uri, tab), do: "?" <> (uri.query |> Query.put("tab", tab) |> Query.drop("page"))

  def page_patch(uri, page), do: "?" <> Query.put(uri.query, "page", to_string(page))

  # Back to the Destinations tab it was opened from, in the same date range.
  def back_path(account, uri) do
    query = uri.query |> SandboxNetworkLive.date_range_query() |> Query.put("tab", "destinations")
    "/#{account.name}/sandboxes/network?" <> query
  end

  defp sandbox_names(_account_id, []), do: %{}

  defp sandbox_names(account_id, ids) do
    from(s in Sandbox, where: s.account_id == ^account_id and s.id in ^ids, select: {s.id, s.name})
    |> Repo.all()
    |> Map.new()
  end

  def attempts(chart, verdict), do: chart |> Map.fetch!(String.to_existing_atom(verdict)) |> Enum.sum()

  def legend_color("denied"), do: "destructive"
  def legend_color("observed"), do: "flaky"
  def legend_color("allowed"), do: "tertiary"

  def outcome_description("denied"), do: dgettext("dashboard_sandboxes", "Attempts the egress policy refused.")

  def outcome_description("observed"),
    do:
      dgettext(
        "dashboard_sandboxes",
        "Attempts the policy would refuse, let through because the sandbox is in observe mode."
      )

  def outcome_description("allowed"), do: dgettext("dashboard_sandboxes", "Attempts the egress policy allowed.")

  def address(%{addr: addr, port: port}), do: if(port in [nil, 0], do: addr, else: "#{addr}:#{port}")

  defdelegate verdict_badge(verdict), to: TuistWeb.SandboxLive
  defdelegate date_presets(), to: SandboxNetworkLive
  defdelegate outcomes(), to: SandboxNetworkLive
  defdelegate oldest_date(), to: SandboxNetworkLive
  defdelegate relative(at), to: SandboxNetworkLive
  defdelegate attempts_chart_options(chart), to: SandboxNetworkLive
  defdelegate attempts_series(chart), to: SandboxNetworkLive
end
