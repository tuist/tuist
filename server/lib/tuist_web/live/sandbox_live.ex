defmodule TuistWeb.SandboxLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import Noora.Filter

  import TuistWeb.SandboxesLive,
    only: [
      display_name: 1,
      flash_alerts: 1,
      gigabytes: 1,
      last_active_at: 1,
      relative_time: 1,
      status: 1,
      time: 1
    ]

  alias Noora.Filter
  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.Sandboxes
  alias Tuist.Sandboxes.DesktopView
  alias Tuist.Sandboxes.Egress
  alias Tuist.Sandboxes.EgressLog
  alias Tuist.Sandboxes.EgressPolicies
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Sandbox
  alias Tuist.Utilities.DateFormatter
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.SandboxesLive
  alias TuistWeb.SandboxNetworkLive
  alias TuistWeb.Utilities.Query

  @refresh_interval 5_000
  @traffic_page_size 25
  @traffic_sorts ~w(requested_at destination)

  @impl true
  def mount(%{"sandbox_id" => id}, _session, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    SandboxesLive.ensure_available!(user, account)

    sandbox =
      case Sandboxes.get_sandbox(account, id) do
        {:ok, sandbox} -> sandbox
        {:error, :not_found} -> raise NotFoundError
      end

    if connected?(socket), do: Process.send_after(self(), :refresh, @refresh_interval)

    {:ok,
     socket
     |> assign(
       head_title: "#{display_name(sandbox)} · #{dgettext("dashboard_sandboxes", "Sandboxes")} · #{account.name} · Tuist",
       can_manage: Authorization.authorize(:sandboxes_update, user, account) == :ok,
       pending: nil,
       desktop_view: DesktopView.available?(sandbox),
       view_state: :idle,
       selected_tab: "overview",
       egress_access?: false,
       egress_log: nil,
       available_filters: available_filters(),
       egress_policies: if(sandbox.platform == :linux, do: EgressPolicies.list(account.id), else: [])
     )
     |> assign_sandbox(sandbox)
     |> assign_egress_access()}
  end

  # The Screen tab starts the stream as it opens, as a runner job's VNC tab
  # does, so a `?tab=screen` link (the view's `dashboard_url`) shows the
  # screen at once. Leaving the tab drops the stream; simstream stops five
  # minutes later unless someone comes back.
  @impl true
  def handle_params(params, uri, socket) do
    tab = selected_tab(params["tab"], socket.assigns)

    socket =
      cond do
        tab == "screen" and connected?(socket) and socket.assigns.view_state == :idle ->
          open_view(socket)

        tab != "screen" and socket.assigns.view_state != :idle ->
          socket |> cancel_async(:view) |> assign(view_state: :idle)

        true ->
          socket
      end

    {:noreply, socket |> assign(selected_tab: tab) |> assign_traffic_params(params, uri) |> assign_egress_log()}
  end

  # What the Network tab's traffic table shows. `preset` and `period` are the
  # date picker's; refreshes read the period anew from `params`, so one that
  # ends now takes in new traffic without redrawing an open picker.
  defp assign_traffic_params(socket, params, uri) do
    %{preset: preset, period: period} = SandboxNetworkLive.date_range(params)
    sort_by = if params["sort_by"] in @traffic_sorts, do: params["sort_by"], else: "requested_at"

    assign(socket,
      uri: URI.parse(uri),
      traffic_params: Map.take(params, ~w(traffic-date-range traffic-start-date traffic-end-date)),
      preset: preset,
      period: period,
      active_filters: Filter.Operations.decode_filters_from_query(params, socket.assigns.available_filters),
      search: String.slice(params["search"] || "", 0, 200),
      sort_by: sort_by,
      sort_order: if(params["sort_order"] in ["asc", "desc"], do: params["sort_order"], else: default_order(sort_by)),
      page: SandboxNetworkLive.parse_page(params["page"])
    )
  end

  defp selected_tab("screen", %{screen_tab: true}), do: "screen"
  defp selected_tab("network", %{sandbox: %Sandbox{platform: :linux}}), do: "network"
  defp selected_tab(_tab, _assigns), do: "overview"

  @impl true
  def handle_info(:refresh, socket) do
    Process.send_after(self(), :refresh, @refresh_interval)
    {:noreply, socket |> refresh_sandbox() |> assign_egress_access() |> assign_egress_log()}
  end

  @impl true
  def handle_event(action, _params, %{assigns: %{pending: nil}} = socket) when action in ["pause", "resume", "archive"] do
    run(socket, String.to_existing_atom(action))
  end

  def handle_event("request_delete", _params, %{assigns: %{can_manage: true}} = socket) do
    {:noreply, push_event(socket, "open-modal", %{id: "sandbox-confirm-delete"})}
  end

  def handle_event("cancel_delete", _params, socket) do
    {:noreply, push_event(socket, "close-modal", %{id: "sandbox-confirm-delete"})}
  end

  def handle_event("delete", _params, %{assigns: %{pending: nil}} = socket) do
    run(push_event(socket, "close-modal", %{id: "sandbox-confirm-delete"}), :delete)
  end

  def handle_event("search", %{"search" => search}, socket),
    do: {:noreply, patch_traffic(socket, Query.put(socket.assigns.uri.query, "search", search))}

  def handle_event(
        "date_range_changed",
        %{"value" => %{"start" => start_date, "end" => end_date}, "preset" => preset},
        socket
      ) do
    query = SandboxNetworkLive.put_date_range(socket.assigns.uri.query, preset, start_date, end_date)
    {:noreply, patch_traffic(socket, query)}
  end

  def handle_event("add_filter", %{"value" => filter_id}, socket) do
    params = Filter.Operations.add_filter_to_query(filter_id, socket, URI.decode_query(socket.assigns.uri.query || ""))

    {:noreply,
     socket
     |> patch_traffic(URI.encode_query(params))
     |> push_event("open-dropdown", %{id: "filter-#{filter_id}-value-dropdown"})
     |> push_event("open-popover", %{id: "filter-#{filter_id}-value-popover"})}
  end

  def handle_event("update_filter", params, socket) do
    params =
      Filter.Operations.update_filters_in_query(params, socket, URI.decode_query(socket.assigns.uri.query || ""))

    {:noreply,
     socket
     |> patch_traffic(URI.encode_query(params))
     |> push_event("close-dropdown", %{id: "all", all: true})
     |> push_event("close-popover", %{id: "all", all: true})}
  end

  # The hook asks again when its socket drops, for a fresh grant.
  def handle_event(event, _params, %{assigns: %{desktop_view: true, view_state: state}} = socket)
      when (event == "start_view" and state in [:idle, :failed]) or (event == "reopen" and state == :streaming) do
    {:noreply, open_view(socket)}
  end

  def handle_event(_event, _params, socket), do: {:noreply, socket}

  @impl true
  def handle_async(:view, {:ok, {:ok, view}}, socket) do
    {:noreply,
     socket
     |> assign(view_state: :streaming)
     |> push_event("desktop-view", %{url: view.websocket_url, token: view.stream_token})}
  end

  def handle_async(:view, result, socket) do
    reason =
      case result do
        {:ok, {:error, reason}} -> reason
        {:exit, _reason} -> :unknown
      end

    {:noreply,
     socket
     |> assign(view_state: :failed)
     |> push_event("desktop-failed", %{message: view_error_message(reason)})}
  end

  def handle_async(:action, {:ok, {:delete, {:ok, _}}}, socket) do
    {:noreply, push_navigate(socket, to: ~p"/#{socket.assigns.selected_account.name}/sandboxes/instances")}
  end

  def handle_async(:action, {:ok, {:pause, {:ok, :skipped}}}, socket) do
    {:noreply,
     socket
     |> assign(:pending, nil)
     |> put_flash(:error, dgettext("dashboard_sandboxes", "The sandbox is busy with an agent task and was not paused."))
     |> refresh_sandbox()}
  end

  def handle_async(:action, {:ok, {:archive, :ok}}, socket) do
    {:noreply,
     socket
     |> assign(:pending, nil)
     |> put_flash(
       :info,
       dgettext("dashboard_sandboxes", "Archiving started. The sandbox shows as archived once its disks are uploaded.")
     )
     |> refresh_sandbox()}
  end

  def handle_async(:action, {:ok, {_action, {:ok, _}}}, socket) do
    {:noreply, socket |> assign(:pending, nil) |> refresh_sandbox()}
  end

  def handle_async(:action, {:ok, {_action, {:error, reason}}}, socket) do
    {:noreply, socket |> assign(:pending, nil) |> put_flash(:error, error_message(reason)) |> refresh_sandbox()}
  end

  def handle_async(:action, {:exit, _reason}, socket) do
    {:noreply,
     socket
     |> assign(:pending, nil)
     |> put_flash(:error, dgettext("dashboard_sandboxes", "Something went wrong. Please retry."))
     |> refresh_sandbox()}
  end

  # Node commands block for up to two minutes, so they run outside the
  # LiveView process. Authorization and the flag are rechecked on every
  # action, since an open page can outlive both.
  defp run(%{assigns: %{selected_account: account, current_user: user, sandbox: sandbox}} = socket, action) do
    if FeatureFlags.sandboxes_enabled?(account) and Authorization.authorize(:sandboxes_update, user, account) == :ok do
      {:noreply,
       socket
       |> assign(:pending, action)
       |> start_async(:action, fn -> {action, perform(action, sandbox)} end)}
    else
      {:noreply, socket}
    end
  end

  # Starting simstream in the sandbox takes a few seconds, and resumes a
  # paused sandbox, so it runs outside the LiveView process and only when the
  # viewer asks. Access is checked again in `DesktopView.page_view/2`.
  defp open_view(%{assigns: %{sandbox: sandbox, current_user_session: session}} = socket) do
    socket
    |> assign(view_state: :starting)
    |> start_async(:view, fn -> DesktopView.page_view(sandbox, session) end)
  end

  defp view_error_message(reason) when reason in [:forbidden, :creator_only, :integration_sandbox, :guest_grant_exceeded],
    do: dgettext("dashboard_sandboxes", "You don't have access to this sandbox's screen.")

  defp view_error_message(:desktop_view_unavailable),
    do:
      dgettext(
        "dashboard_sandboxes",
        "This sandbox's image predates live view. Sandboxes created after the next image update show it."
      )

  defp view_error_message(:ports_unavailable),
    do: dgettext("dashboard_sandboxes", "Live view is not available on this server.")

  defp view_error_message(_reason),
    do: dgettext("dashboard_sandboxes", "The live view could not start. Retry in a moment.")

  # An idle pause leaves a sandbox an agent is working in alone.
  defp perform(:pause, sandbox), do: Sandboxes.pause_idle(sandbox.id)
  defp perform(:resume, sandbox), do: Sandboxes.resume(sandbox)
  defp perform(:delete, sandbox), do: Sandboxes.delete(sandbox)
  defp perform(:archive, sandbox), do: Sandboxes.archive(sandbox)

  defp error_message({:invalid_state, _state}),
    do: dgettext("dashboard_sandboxes", "The sandbox changed state in the meantime. Please retry.")

  defp error_message(:sandbox_concurrency_limit),
    do: dgettext("dashboard_sandboxes", "Resuming would exceed this account's Linux vCPU or memory limit.")

  defp error_message(:sandbox_macos_concurrency_limit),
    do: dgettext("dashboard_sandboxes", "Resuming would exceed this account's macOS vCPU limit.")

  defp error_message(:sandbox_member_concurrency_limit),
    do: dgettext("dashboard_sandboxes", "Its creator is already running as many sandboxes as each member may.")

  defp error_message(:allowance_exhausted),
    do:
      dgettext(
        "dashboard_sandboxes",
        "The account has used this month's free runner minutes, which sandboxes share. Upgrade the plan to resume this sandbox, or wait until next month."
      )

  defp error_message(reason) when reason in [:not_connected, :node_disconnected, :no_node, :timeout],
    do: dgettext("dashboard_sandboxes", "The machine running this sandbox is unreachable. Please retry.")

  defp error_message(_reason), do: dgettext("dashboard_sandboxes", "Something went wrong. Please retry.")

  defp refresh_sandbox(%{assigns: %{selected_account: account, sandbox: sandbox}} = socket) do
    case Sandboxes.get_sandbox(account, sandbox.id) do
      {:ok, sandbox} ->
        assign_sandbox(socket, sandbox)

      {:error, :not_found} ->
        socket
        |> put_flash(:info, dgettext("dashboard_sandboxes", "This sandbox was deleted."))
        |> push_navigate(to: ~p"/#{account.name}/sandboxes/instances")
    end
  end

  # A sandbox archived or failed while its screen shows falls back to the
  # Overview, which is all it has then.
  defp assign_sandbox(socket, sandbox) do
    [sandbox] = Sandboxes.preload_creators([sandbox])
    screen_tab = socket.assigns.desktop_view and sandbox.state in [:running, :paused, :resuming]
    socket = assign(socket, sandbox: sandbox, screen_tab: screen_tab)

    if screen_tab or socket.assigns.selected_tab != "screen",
      do: socket,
      else: socket |> cancel_async(:view) |> assign(selected_tab: "overview", view_state: :idle)
  end

  # Reading what a sandbox reached takes the access running commands in it
  # does, as in the API and MCP.
  defp egress_access?(user, sandbox), do: not sandbox.simulator_host and Ports.authorize(user, sandbox) == :ok

  defp assign_egress_access(%{assigns: %{current_user: user, sandbox: sandbox}} = socket),
    do: assign(socket, egress_access?: egress_access?(user, sandbox))

  # Read only while the Network tab, which only Linux sandboxes have, shows it.
  # Logs who reads it each time the tab opens, not every refresh.
  defp assign_egress_log(%{assigns: %{egress_access?: true, selected_tab: "network"} = assigns} = socket) do
    if is_nil(assigns.egress_log),
      do: Sandboxes.log_guest_action(assigns.sandbox, "egress log", assigns.current_user)

    {records, has_next_page?} =
      EgressLog.entries(assigns.sandbox, SandboxNetworkLive.date_range(assigns.traffic_params).period,
        page: assigns.page,
        page_size: @traffic_page_size,
        sort_by: assigns.sort_by,
        sort_order: assigns.sort_order,
        search: assigns.search,
        filters:
          for(
            %{value: value} = filter when not is_nil(value) <- assigns.active_filters,
            do: {filter.id, filter.operator, value}
          )
      )

    assign(socket, egress_log: %{records: records, has_next_page?: has_next_page?})
  end

  defp assign_egress_log(socket), do: assign(socket, egress_log: nil)

  # Back on the first page, since what the table holds changed.
  defp patch_traffic(%{assigns: %{uri: uri}} = socket, query),
    do: push_patch(socket, to: uri.path <> "?" <> Query.drop(query, "page"))

  def traffic_page_patch(uri, page), do: "?" <> Query.put(uri.query, "page", to_string(page))

  @doc "Sorting by `column`: the current one flips its order, another starts in its default. Back to page 1."
  def traffic_sort_patch(assigns, column) do
    order =
      if assigns.sort_by == column,
        do: if(assigns.sort_order == "asc", do: "desc", else: "asc"),
        else: default_order(column)

    "?" <>
      (assigns.uri.query |> Query.put("sort_by", column) |> Query.put("sort_order", order) |> Query.drop("page"))
  end

  defp default_order("destination"), do: "asc"
  defp default_order(_sort_by), do: "desc"

  def traffic_sort_options do
    [
      {"requested_at", dgettext("dashboard_sandboxes", "Requested at")},
      {"destination", dgettext("dashboard_sandboxes", "Destination")}
    ]
  end

  def traffic_sort_label(sort_by), do: traffic_sort_options() |> List.keyfind(sort_by, 0) |> elem(1)

  defp available_filters do
    outcomes = SandboxNetworkLive.outcomes()

    [
      %Filter.Filter{
        id: "outcome",
        field: :outcome,
        display_name: dgettext("dashboard_sandboxes", "Outcome"),
        searchable: false,
        type: :option,
        options: outcomes,
        options_display_names: Map.new(outcomes, &{&1, verdict_badge(&1).label}),
        options_badge_colors: Map.new(outcomes, &{&1, verdict_badge(&1).color}),
        operator: :==,
        value: nil
      },
      %Filter.Filter{
        id: "type",
        field: :type,
        display_name: dgettext("dashboard_sandboxes", "Type"),
        searchable: false,
        type: :option,
        options: ~w(dns tcp udp icmp),
        options_display_names: %{
          "dns" => dgettext("dashboard_sandboxes", "Lookup"),
          "tcp" => "TCP",
          "udp" => "UDP",
          "icmp" => "ICMP"
        },
        operator: :==,
        value: nil
      }
    ]
  end

  def traffic_row_key(record) do
    Enum.join(
      [
        DateTime.to_unix(record.last_seen, :millisecond),
        record.kind,
        record.host,
        record.addr,
        record.port,
        record.protocol,
        record.verdict
      ],
      "-"
    )
  end

  @doc "Why the traffic table is empty, as `{title, subtitle}`."
  def no_traffic(%{active_filters: filters, search: search}) when filters != [] or search != "",
    do:
      {dgettext("dashboard_sandboxes", "No matching traffic"),
       dgettext("dashboard_sandboxes", "Change the search, the filters or the period to see more.")}

  def no_traffic(%{sandbox: %Sandbox{egress: nil}}),
    do:
      {dgettext("dashboard_sandboxes", "No traffic in this period"),
       dgettext("dashboard_sandboxes", "Traffic is logged only while the sandbox has a network policy.")}

  def no_traffic(_assigns),
    do:
      {dgettext("dashboard_sandboxes", "No traffic in this period"),
       dgettext("dashboard_sandboxes", "Lookups and connections show up here about 15 seconds after they happen.")}

  @doc "The name of the policy the sandbox follows, or nil when its rules are its own or the policy is gone."
  def egress_policy_name(%Sandbox{egress_policy_id: nil}, _policies), do: nil

  def egress_policy_name(%Sandbox{egress_policy_id: id}, policies),
    do: Enum.find_value(policies, &(&1.id == id && &1.name))

  def observing?(sandbox), do: not is_nil(sandbox.egress) and Egress.observe?(sandbox.egress)

  def egress_summary(nil), do: dgettext("dashboard_sandboxes", "Open to the internet")

  def egress_summary(%{"cidrs" => [], "domains" => []} = egress),
    do:
      if(Egress.observe?(egress),
        do: dgettext("dashboard_sandboxes", "Logging all traffic (no internet once enforced)"),
        else: dgettext("dashboard_sandboxes", "No internet")
      )

  def egress_summary(egress) do
    count = length(Map.get(egress, "cidrs", [])) + length(Map.get(egress, "domains", []))

    if Egress.observe?(egress),
      do:
        dngettext(
          "dashboard_sandboxes",
          "Observing %{count} allowed destination",
          "Observing %{count} allowed destinations",
          count
        ),
      else: dngettext("dashboard_sandboxes", "%{count} allowed destination", "%{count} allowed destinations", count)
  end

  def verdict_badge("allowed"), do: %{label: dgettext("dashboard_sandboxes", "Allowed"), color: "success"}
  def verdict_badge("denied"), do: %{label: dgettext("dashboard_sandboxes", "Blocked"), color: "destructive"}
  def verdict_badge("observed"), do: %{label: dgettext("dashboard_sandboxes", "Would block"), color: "warning"}

  def destination(%{kind: "dns", host: host}), do: host

  def destination(%{kind: "connection"} = record) do
    target = Enum.join(Enum.reject([record.addr, record.port], &is_nil/1), ":")
    if record.host, do: "#{record.host} (#{target})", else: target
  end

  # Whether a record sums several attempts. A resolver's A and AAAA questions
  # for a name, which sandboxd joins within a second, are one lookup.
  def combined?(%{kind: "dns", count: 2} = record), do: DateTime.diff(record.last_seen, record.first_seen) >= 1
  def combined?(%{count: count}), do: count > 1

  def traffic_kind(%{kind: "dns"}), do: dgettext("dashboard_sandboxes", "Lookup")
  def traffic_kind(%{protocol: protocol}), do: String.upcase(protocol || "")

  def can_pause?(%Sandbox{state: :running, residency_work_id: nil}), do: true
  def can_pause?(%Sandbox{}), do: false

  # Amp resumes and restores its Orbs itself when the next turn starts.
  def can_resume?(%Sandbox{state: state, amp_orb_id: nil}) when state in [:paused, :archived], do: true
  def can_resume?(%Sandbox{}), do: false

  def archiving?(%Sandbox{archive_upload_id: upload_id}), do: not is_nil(upload_id)

  def can_delete?(%Sandbox{state: state}), do: state in [:running, :paused, :archived, :error]
end
