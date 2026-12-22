defmodule TuistWeb.SandboxNetworkLive do
  @moduledoc """
  The account's network, in two tabs. Overview: its named egress policies
  (`Tuist.Sandboxes.EgressPolicies`), which admins create, edit and delete
  here, under a chart of its attempts by outcome in a chosen period. Destinations: every destination its Linux sandboxes with an egress
  policy reached in that period, paginated, one row per destination with
  the attempts of each outcome it had, each leading to the destination's
  page (`SandboxNetworkDestinationLive`). Each sandbox's own traffic and
  policy are on its page (`SandboxLive`).
  """
  use TuistWeb, :live_view
  use Noora

  import Noora.Filter
  import TuistWeb.SandboxesLive, only: [flash_alerts: 1, relative_time: 1]

  alias Noora.Filter
  alias Tuist.Authorization
  alias Tuist.Sandboxes.Egress
  alias Tuist.Sandboxes.EgressLog
  alias Tuist.Sandboxes.EgressPolicies
  alias TuistWeb.Helpers.DatePicker
  alias TuistWeb.SandboxesLive
  alias TuistWeb.SandboxLive
  alias TuistWeb.Utilities.Query

  @outcomes ~w(denied observed allowed)
  @sorts ~w(attempts sandboxes last_seen first_reached destination)
  @page_size 25
  # `sandbox_egress_events` keeps 30 days.
  @retention_days 30
  @date_prefix "traffic"
  @policy_modal_id "sandbox-egress-policy-modal"
  @delete_policy_modal_id "sandbox-egress-policy-delete-modal"

  @impl true
  def mount(_params, _session, %{assigns: %{selected_account: account, current_user: user}} = socket) do
    SandboxesLive.ensure_available!(user, account)

    {:ok,
     socket
     |> assign(
       head_title: "#{dgettext("dashboard_sandboxes", "Network")} · #{account.name} · Tuist",
       available_filters: available_filters(),
       can_manage_policies: can_manage_policies?(user, account),
       policy_modal_id: @policy_modal_id,
       delete_policy_modal_id: @delete_policy_modal_id,
       deleting_policy: nil
     )
     |> assign_policies()
     |> assign_policy_form(nil, false)}
  end

  @impl true
  def handle_params(params, uri, %{assigns: %{selected_account: account}} = socket) do
    %{preset: preset, period: period} = date_range(params)
    active_filters = Filter.Operations.decode_filters_from_query(params, socket.assigns.available_filters)
    search = String.slice(params["search"] || "", 0, 200)
    sort_by = if params["sort_by"] in @sorts, do: params["sort_by"], else: "attempts"
    sort_order = if params["sort_order"] in ["asc", "desc"], do: params["sort_order"], else: default_order(sort_by)
    tab = if params["tab"] == "destinations", do: "destinations", else: "overview"

    socket =
      assign(socket,
        uri: URI.parse(uri),
        tab: tab,
        preset: preset,
        period: period,
        active_filters: active_filters,
        search: search,
        sort_by: sort_by,
        sort_order: sort_order
      )

    {:noreply,
     case tab do
       "overview" -> assign(socket, chart: EgressLog.attempts_over_time(account.id, period))
       "destinations" -> assign_destinations(socket, parse_page(params["page"]))
     end}
  end

  # Every destination in the period, matching the toolbar, a page at a time.
  defp assign_destinations(%{assigns: assigns} = socket, page) do
    rows =
      assigns.selected_account.id
      |> EgressLog.account_traffic(assigns.period)
      |> Enum.filter(&(matches_filters?(&1, assigns.active_filters) and matches_search?(&1, assigns.search)))
      |> sort(assigns.sort_by, assigns.sort_order)

    assign(socket,
      page: page,
      rows: rows |> Enum.drop((page - 1) * @page_size) |> Enum.take(@page_size),
      has_next_page?: length(rows) > page * @page_size
    )
  end

  @doc "The page's `tab`, back on its first page, in the same date range."
  def tab_patch(uri, tab), do: "?" <> ((uri.query || "") |> Query.put("tab", tab) |> Query.drop("page"))

  @impl true
  def handle_event("search", %{"search" => search}, %{assigns: assigns} = socket) do
    query = assigns.uri.query |> Query.put("search", search) |> Query.drop("page")
    {:noreply, push_patch(socket, to: list_path(assigns.selected_account, query))}
  end

  def handle_event(
        "date_range_changed",
        %{"value" => %{"start" => start_date, "end" => end_date}, "preset" => preset},
        socket
      ) do
    query = socket.assigns.uri.query |> put_date_range(preset, start_date, end_date) |> Query.drop("page")
    {:noreply, push_patch(socket, to: list_path(socket.assigns.selected_account, query))}
  end

  def handle_event("add_filter", %{"value" => filter_id}, socket) do
    params = Filter.Operations.add_filter_to_query(filter_id, socket, decoded_query(socket))

    {:noreply,
     socket
     |> push_patch(to: list_path(socket.assigns.selected_account, params |> Map.delete("page") |> URI.encode_query()))
     |> push_event("open-dropdown", %{id: "filter-#{filter_id}-value-dropdown"})
     |> push_event("open-popover", %{id: "filter-#{filter_id}-value-popover"})}
  end

  def handle_event("update_filter", params, socket) do
    params = Filter.Operations.update_filters_in_query(params, socket, decoded_query(socket))

    {:noreply,
     socket
     |> push_patch(to: list_path(socket.assigns.selected_account, params |> Map.delete("page") |> URI.encode_query()))
     |> push_event("close-dropdown", %{id: "all", all: true})
     |> push_event("close-popover", %{id: "all", all: true})}
  end

  def handle_event("new_policy", _params, socket) do
    {:noreply,
     socket |> authorize_policies!() |> assign_policy_form(nil) |> push_event("open-modal", %{id: @policy_modal_id})}
  end

  def handle_event("edit_policy", %{"id" => id}, socket) do
    socket = authorize_policies!(socket)

    case EgressPolicies.get(socket.assigns.selected_account.id, id) do
      {:ok, policy} ->
        {:noreply, socket |> assign_policy_form(policy) |> push_event("open-modal", %{id: @policy_modal_id})}

      {:error, _reason} ->
        {:noreply, assign_policies(socket)}
    end
  end

  def handle_event("dismiss_policy_modal", _params, socket),
    do:
      {:noreply,
       socket |> update(:policy_form, &%{&1 | open?: false}) |> push_event("close-modal", %{id: @policy_modal_id})}

  def handle_event("save_policy", %{"policy" => params}, socket) do
    socket = authorize_policies!(socket)
    mode = if params["mode"] == "observe", do: "observe", else: "enforce"

    with {:ok, egress} <- Egress.from_entries(params["entries"] || "", mode),
         attrs = %{
           "name" => String.trim(params["name"] || ""),
           "egress" => egress,
           "default" => params["default"] == "true"
         },
         {:ok, _policy} <- write_policy(socket, attrs) do
      {:noreply,
       socket
       |> assign_policies()
       |> update(:policy_form, &%{&1 | open?: false})
       |> push_event("close-modal", %{id: @policy_modal_id})
       |> clear_flash()
       |> put_flash(:info, dgettext("dashboard_sandboxes", "Policy saved. Sandboxes created from now on follow it."))}
    else
      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign_policy_error(socket, params, changeset_message(changeset))}

      {:error, :egress_policy_limit} ->
        {:noreply, assign_policy_error(socket, params, policy_limit_message())}

      {:error, {:egress_change_limit, seconds}} ->
        {:noreply, assign_policy_error(socket, params, change_limit_message(seconds))}

      {:error, :egress_policy_not_found} ->
        {:noreply, assign_policies(socket)}

      {:error, message} when is_binary(message) ->
        {:noreply, assign_policy_error(socket, params, message)}
    end
  end

  def handle_event("request_delete_policy", %{"id" => id}, socket) do
    socket = authorize_policies!(socket)

    case EgressPolicies.get(socket.assigns.selected_account.id, id) do
      {:ok, policy} ->
        {:noreply, socket |> assign(deleting_policy: policy) |> push_event("open-modal", %{id: @delete_policy_modal_id})}

      {:error, _reason} ->
        {:noreply, assign_policies(socket)}
    end
  end

  def handle_event("cancel_delete_policy", _params, socket),
    do: {:noreply, socket |> assign(deleting_policy: nil) |> push_event("close-modal", %{id: @delete_policy_modal_id})}

  def handle_event("confirm_delete_policy", _params, %{assigns: %{deleting_policy: %{} = policy}} = socket) do
    socket = authorize_policies!(socket)

    socket =
      case EgressPolicies.delete(policy, socket.assigns.current_user) do
        {:error, {:egress_change_limit, seconds}} -> put_flash(socket, :error, change_limit_message(seconds))
        # One deleted in the meantime is gone, as asked.
        _deleted_or_gone -> clear_flash(socket)
      end

    {:noreply,
     socket
     |> assign(deleting_policy: nil)
     |> assign_policies()
     |> push_event("close-modal", %{id: @delete_policy_modal_id})}
  end

  def handle_event("confirm_delete_policy", _params, socket), do: {:noreply, socket}

  defp write_policy(%{assigns: %{policy_form: %{policy: nil}, selected_account: account, current_user: user}}, attrs),
    do: EgressPolicies.create(account.id, attrs, user.id, user)

  defp write_policy(%{assigns: %{policy_form: %{policy: policy}, current_user: user}}, attrs),
    do: EgressPolicies.update(policy, attrs, user)

  # Admins only, like the API's and MCP's policy writes; checked on every
  # write, since mount's check is only as fresh as the socket.
  defp can_manage_policies?(user, account),
    do: Authorization.authorize(:account_sandbox_settings_update, user, account) == :ok

  defp authorize_policies!(%{assigns: %{current_user: user, selected_account: account}} = socket) do
    if not can_manage_policies?(user, account) do
      raise TuistWeb.Errors.UnauthorizedError,
            dgettext("dashboard_sandboxes", "You are not authorized to perform this action.")
    end

    socket
  end

  defp assign_policies(%{assigns: %{selected_account: account}} = socket),
    do: assign(socket, policies: EgressPolicies.list(account.id))

  # The form's values: the policy's when editing one, else a new policy's,
  # which blocks what isn't listed. The form renders only while the modal is
  # open, so each opening starts from these values rather than what the
  # browser's inputs kept from the last one.
  defp assign_policy_form(socket, policy, open? \\ true) do
    assign(socket,
      policy_form: %{
        open?: open?,
        policy: policy,
        name: (policy && policy.name) || "",
        entries: Egress.entries(policy && policy.egress),
        mode: if(policy && Egress.observe?(policy.egress), do: "observe", else: "enforce"),
        default: (policy && policy.default) || false,
        error: nil
      }
    )
  end

  # Keeps what was typed, so a mistake doesn't wipe the form.
  defp assign_policy_error(socket, params, message) do
    update(socket, :policy_form, fn form ->
      %{
        form
        | name: params["name"] || "",
          entries: params["entries"] || "",
          mode: if(params["mode"] == "observe", do: "observe", else: "enforce"),
          default: params["default"] == "true",
          error: message
      }
    end)
  end

  defp changeset_message(changeset) do
    changeset
    |> Ecto.Changeset.traverse_errors(fn {message, opts} ->
      Enum.reduce(opts, message, fn {key, value}, acc -> String.replace(acc, "%{#{key}}", to_string(value)) end)
    end)
    |> Enum.map_join(". ", fn {field, messages} -> "#{Phoenix.Naming.humanize(field)} #{Enum.join(messages, ", ")}" end)
  end

  defp policy_limit_message,
    do:
      dgettext("dashboard_sandboxes", "An account can have at most %{count} policies. Delete one first.",
        count: EgressPolicies.max_per_account()
      )

  @doc "Why an egress change was refused for coming too soon (`EgressPolicies.allow_change/2`)."
  def change_limit_message(seconds) do
    dngettext(
      "dashboard_sandboxes",
      "This account changed its sandboxes' network access too often. Retry in %{count} minute.",
      "This account changed its sandboxes' network access too often. Retry in %{count} minutes.",
      div(seconds + 59, 60)
    )
  end

  @doc "What a policy allows, in a few words."
  def policy_summary(%{"cidrs" => [], "domains" => []}), do: dgettext("dashboard_sandboxes", "No internet")

  def policy_summary(egress) do
    count = length(Map.get(egress, "cidrs", [])) + length(Map.get(egress, "domains", []))
    dngettext("dashboard_sandboxes", "%{count} destination", "%{count} destinations", count)
  end

  @doc """
  The picker's period, with its start held within the log's 30 days: older
  traffic is gone, and a range reaching past it would look empty. The
  picker works in whole seconds, so the end runs to the close of its second
  to take in traffic logged moments ago.
  """
  def date_range(params) do
    %{preset: preset, period: {start_at, end_at}} =
      DatePicker.date_picker_params(params, @date_prefix, default_preset: "last-24-hours", default_days: 1)

    oldest = DateTime.add(DateTime.utc_now(), -@retention_days, :day)
    %{preset: preset, period: {Enum.max([start_at, oldest], DateTime), DateTime.add(end_at, 1, :second)}}
  end

  @doc "`query` with the picker's choice, as `DatePicker.date_picker_params/3` reads it back."
  def put_date_range(query, "custom", start_date, end_date) do
    query
    |> Query.put("#{@date_prefix}-date-range", "custom")
    |> Query.put("#{@date_prefix}-start-date", start_date)
    |> Query.put("#{@date_prefix}-end-date", end_date)
  end

  def put_date_range(query, preset, _start_date, _end_date),
    do:
      query
      |> Query.put("#{@date_prefix}-date-range", preset)
      |> Query.drop("#{@date_prefix}-start-date")
      |> Query.drop("#{@date_prefix}-end-date")

  @doc "The date-range parameters of `query`, to carry from the list to a destination and back."
  def date_range_query(query) do
    query
    |> Kernel.||("")
    |> URI.decode_query()
    |> Map.take(Enum.map(~w(date-range start-date end-date), &"#{@date_prefix}-#{&1}"))
    |> URI.encode_query()
  end

  def date_presets do
    [
      %{id: "last-24-hours", label: dgettext("dashboard_sandboxes", "Last 24 hours"), period: {24, :hour}},
      %{id: "last-7-days", label: dgettext("dashboard_sandboxes", "Last 7 days"), period: {7, :day}},
      %{id: "last-30-days", label: dgettext("dashboard_sandboxes", "Last 30 days"), period: {30, :day}},
      %{id: "custom", label: dgettext("dashboard_sandboxes", "Custom")}
    ]
  end

  def oldest_date, do: Date.add(Date.utc_today(), -@retention_days)

  defp matches_search?(_row, ""), do: true
  defp matches_search?(row, search), do: String.contains?(String.downcase(row.destination), String.downcase(search))

  # Outcome `==` keeps destinations that had that outcome; `!=` those that didn't.
  defp matches_filters?(row, filters) do
    Enum.all?(filters, fn
      %{id: "outcome", operator: :==, value: value} when not is_nil(value) -> Map.has_key?(row.outcomes, value)
      %{id: "outcome", operator: :!=, value: value} when not is_nil(value) -> not Map.has_key?(row.outcomes, value)
      %{id: "first_reached", operator: :==, value: "new"} -> row.new
      %{id: "first_reached", operator: :!=, value: "new"} -> not row.new
      _filter -> true
    end)
  end

  defp sort(rows, field, order) when field in ["last_seen", "first_reached"],
    do: Enum.sort_by(rows, &Map.fetch!(&1, String.to_existing_atom(field)), {String.to_existing_atom(order), DateTime})

  defp sort(rows, field, order),
    do: Enum.sort_by(rows, &Map.fetch!(&1, String.to_existing_atom(field)), String.to_existing_atom(order))

  defp default_order("destination"), do: "asc"
  defp default_order(_sort_by), do: "desc"

  def sort_options do
    [
      {"attempts", dgettext("dashboard_sandboxes", "Attempts")},
      {"sandboxes", dgettext("dashboard_sandboxes", "Sandboxes")},
      {"last_seen", dgettext("dashboard_sandboxes", "Last seen")},
      {"first_reached", dgettext("dashboard_sandboxes", "First reached")},
      {"destination", dgettext("dashboard_sandboxes", "Destination")}
    ]
  end

  def sort_label(sort_by), do: sort_options() |> List.keyfind(sort_by, 0) |> elem(1)

  @doc "Sorting by `column`: the current one flips its order, another starts in its default. Back to page 1."
  def sort_patch(assigns, column) do
    order =
      if assigns.sort_by == column,
        do: if(assigns.sort_order == "asc", do: "desc", else: "asc"),
        else: default_order(column)

    list_path(
      assigns.selected_account,
      assigns.uri.query |> Query.put("sort_by", column) |> Query.put("sort_order", order) |> Query.drop("page")
    )
  end

  def page_patch(assigns, page),
    do: list_path(assigns.selected_account, Query.put(assigns.uri.query, "page", to_string(page)))

  def destination_path(account, destination, uri) do
    query = date_range_query(uri.query)

    "/#{account.name}/sandboxes/network/#{URI.encode(destination, &URI.char_unreserved?/1)}" <>
      if(query == "", do: "", else: "?" <> query)
  end

  defp list_path(account, query),
    do: "/#{account.name}/sandboxes/network" <> if(query in [nil, ""], do: "", else: "?" <> query)

  # `Filter.Operations` decodes `uri.query` itself, which raises on a URL without one.
  defp decoded_query(%{assigns: %{uri: %URI{query: nil}}}), do: %{}
  defp decoded_query(%{assigns: %{uri: %URI{query: query}}}), do: URI.decode_query(query)

  def parse_page(value) do
    case Integer.parse(value || "1") do
      {page, ""} when page > 0 -> page
      _ -> 1
    end
  end

  defp available_filters do
    [
      %Filter.Filter{
        id: "outcome",
        field: :outcome,
        display_name: dgettext("dashboard_sandboxes", "Outcome"),
        searchable: false,
        type: :option,
        options: @outcomes,
        options_display_names: Map.new(@outcomes, &{&1, SandboxLive.verdict_badge(&1).label}),
        options_badge_colors: Map.new(@outcomes, &{&1, SandboxLive.verdict_badge(&1).color}),
        operator: :==,
        value: nil
      },
      # New: first reached by the account in the last 7 days (`EgressLog.account_traffic/2`).
      %Filter.Filter{
        id: "first_reached",
        field: :first_reached,
        display_name: dgettext("dashboard_sandboxes", "First reached"),
        searchable: false,
        type: :option,
        options: ["new"],
        options_display_names: %{"new" => dgettext("dashboard_sandboxes", "In the last 7 days")},
        options_badge_colors: %{"new" => "attention"},
        operator: :==,
        value: nil
      }
    ]
  end

  def outcomes, do: @outcomes

  @doc """
  The attempts chart's options: the sandboxes bar layout, labelled by hour
  when its bars are hours and with only the first and last labelled, as the
  Prebuilds chart does.
  """
  def attempts_chart_options(%{dates: dates}) do
    hourly? = match?([%DateTime{} | _], dates)

    put_in(
      SandboxesLive.concurrency_chart_options(if(hourly?, do: "last-24-hours", else: "")),
      [:xAxis, :axisLabel, :customValues],
      [List.first(dates), List.last(dates)]
    )
  end

  @bar_radius 2

  @doc """
  The attempts chart's bars, one stacked segment per outcome in the badges'
  colors, Blocked at the bottom, leaving out outcomes that didn't happen.
  Only a stack's outer ends are rounded, so touching segments meet square.
  """
  def attempts_series(chart) do
    r = @bar_radius
    stacks = Enum.zip([chart.denied, chart.observed, chart.allowed])

    for {verdict, position} <- Enum.with_index(@outcomes),
        Enum.any?(Map.fetch!(chart, String.to_existing_atom(verdict)), &(&1 > 0)) do
      %{
        name: SandboxLive.verdict_badge(verdict).label,
        color:
          Map.fetch!(
            %{
              "denied" => "var:noora-chart-destructive",
              "observed" => "var:noora-chart-flaky",
              "allowed" => "var:noora-chart-tertiary"
            },
            verdict
          ),
        type: "bar",
        stack: "attempts",
        barMaxWidth: 18,
        data:
          chart.dates
          |> Enum.zip(stacks)
          |> Enum.map(fn {date, stack} ->
            values = Tuple.to_list(stack)
            filled = for {value, i} <- Enum.with_index(values), value > 0, do: i
            # [top-left, top-right, bottom-right, bottom-left]; the stack grows upward.
            top = if position == List.last(filled), do: r, else: 0
            bottom = if position == List.first(filled), do: r, else: 0
            %{value: [date, Enum.at(values, position)], itemStyle: %{borderRadius: [top, top, bottom, bottom]}}
          end)
      }
    end
  end

  @doc "The row's outcomes, worst first, as `{verdict, attempts}`."
  def row_outcomes(outcomes),
    do: for(verdict <- @outcomes, Map.has_key?(outcomes, verdict), do: {verdict, outcomes[verdict]})

  def relative(at), do: relative_time(at)

  defdelegate verdict_badge(verdict), to: SandboxLive
end
