defmodule TuistWeb.SimulatorLive.Network do
  @moduledoc """
  The simulator page's Network tab: the requests the simulator's apps made
  (`Tuist.Sandboxes.Simulators.network_requests/2`), which `TuistWeb.SimulatorLive`
  polls while the tab shows. Above the list, a waterfall draws each request
  on a shared timeline with the simulator's activity as markers, and dragging
  across it (the `SimulatorNetwork` hook) narrows the list to that
  window. A request opens in place with its timing, and its headers and
  bodies when it was recorded with them.
  """
  use TuistWeb, :html
  use Noora

  alias Tuist.Utilities.ByteFormatter

  # The page keeps the newest requests of the capture, as the API reads them.
  @max_requests 1000
  # A body shown on the page; the HAR has it whole.
  @max_shown_body 64_000
  # Lanes the waterfall stacks before overlapping requests share them, so a
  # busy capture keeps its height.
  @max_lanes 20
  # Past these many, lanes are thinner so the waterfall stays short.
  @tall_lanes 6
  @kinds ~w(all api img doc failed)

  def max_requests, do: @max_requests
  def kinds, do: @kinds

  @doc """
  Merges a read past the cursor into the requests the page holds, newest
  first: a request seen again (it was pending) is replaced where it is.
  """
  def merge(_requests, %{reset: true, requests: new}), do: merge([], %{reset: false, requests: new})

  def merge(requests, %{requests: new}) do
    by_id = Map.new(new, &{&1.id, &1})
    kept = Enum.map(requests, &Map.get(by_id, &1.id, &1))
    known = MapSet.new(requests, & &1.id)
    added = new |> Enum.reject(&MapSet.member?(known, &1.id)) |> Enum.reverse()

    (added ++ kept)
    |> Enum.sort_by(&started_ms/1, :desc)
    |> Enum.take(@max_requests)
  end

  @doc "The requests the filters and the waterfall's window leave, newest first."
  def visible(requests, filter, kind, range) do
    filter = String.downcase(String.trim(filter || ""))

    Enum.filter(requests, fn request ->
      (filter == "" or String.contains?(String.downcase(request.url), filter)) and
        (kind == "all" or kind(request) == kind or (kind == "failed" and failed?(request))) and
        in_range?(request, range)
    end)
  end

  defp in_range?(_request, nil), do: true
  defp in_range?(%{state: "pending"} = request, {_from, to}), do: started_ms(request) <= to
  defp in_range?(request, {from, to}), do: started_ms(request) <= to and ended_ms(request) >= from

  @doc "What the type chips sort a request into, by its content type."
  def kind(%{mime_type: mime}) when is_binary(mime) do
    cond do
      String.starts_with?(mime, "image/") -> "img"
      String.starts_with?(mime, "text/html") or String.contains?(mime, ["css", "javascript", "font"]) -> "doc"
      true -> "api"
    end
  end

  def kind(_request), do: "api"

  def failed?(%{state: "failed"}), do: true
  def failed?(%{status: status}) when is_integer(status), do: status >= 400
  def failed?(_request), do: false

  defp started_ms(%{started_at_ms: ms}) when is_integer(ms), do: ms
  defp started_ms(_request), do: 0

  defp ended_ms(%{duration_ms: ms} = request) when is_integer(ms), do: started_ms(request) + ms
  defp ended_ms(request), do: started_ms(request)

  @doc """
  The waterfall over `requests`: the time window it shows, which is `range`
  when one is focused and else everything the requests span, and each
  request's bar in lanes, packed so bars that don't overlap share one, up to
  `@max_lanes`, where the lane that frees up first takes the next bar. `marks`
  are the activity entries inside the window. Ticks and the window's bounds
  are labeled as time since the first request, like the build timeline.
  """
  def waterfall(requests, marks, range \\ nil)
  def waterfall([], _marks, _range), do: nil

  # A pending request runs to the capture's end: the newest request's end, so
  # one an app abandoned when it quit doesn't stretch the window forever.
  def waterfall(requests, marks, range) do
    origin = requests |> Enum.map(&started_ms/1) |> Enum.min()
    capture_end = requests |> Enum.map(&ended_ms/1) |> Enum.max() |> max(origin + 1000)
    {from, to} = window(range, origin, capture_end)
    span = to - from
    percent = fn ms -> Float.round((ms - from) / span * 100, 2) end

    {bars, lanes} =
      requests
      |> Enum.map(&{&1, started_ms(&1), if(&1.state == "pending", do: capture_end, else: ended_ms(&1))})
      |> Enum.filter(fn {_request, start, finish} -> finish >= from and start <= to end)
      |> Enum.sort_by(&elem(&1, 1))
      |> Enum.map_reduce([], fn {request, start, finish}, lanes ->
        finish = max(finish, start + div(span, 100))
        lane = lane(lanes, start)
        lanes = if lane == length(lanes), do: lanes ++ [finish], else: List.update_at(lanes, lane, &max(&1, finish))
        left = max(start, from)

        {%{
           id: request.id,
           left: percent.(left),
           width: max(Float.round((min(finish, to) - left) / span * 100, 2), 0.4),
           lane: lane,
           kind: bar_kind(request)
         }, lanes}
      end)

    %{
      origin: origin,
      from: from,
      to: to,
      focused?: range != nil,
      label: "#{offset(from - origin, span)} – #{offset(to - origin, span)}",
      bars: bars,
      lanes: max(length(lanes), 1),
      lane_height: if(length(lanes) > @tall_lanes, do: 4, else: 9),
      bar_height: if(length(lanes) > @tall_lanes, do: 3, else: 6),
      ticks: Enum.map(0..3, &%{label: offset(from - origin + div(span * &1, 3), span)}),
      marks:
        for %{at: at} = mark <- marks, ms = DateTime.to_unix(at, :millisecond), ms >= from, ms <= to do
          %{left: percent.(ms), label: mark.label}
        end
    }
  end

  # `lanes` holds when each lane's last bar ends.
  defp lane(lanes, start) do
    cond do
      free = Enum.find_index(lanes, &(&1 < start)) -> free
      length(lanes) < @max_lanes -> length(lanes)
      true -> Enum.find_index(lanes, &(&1 == Enum.min(lanes)))
    end
  end

  # A focused window keeps its end as new requests arrive, so it doesn't drift.
  defp window({from, to}, origin, _capture_end) when to > from, do: {max(from, origin), max(to, origin + 1)}
  defp window(_range, origin, capture_end), do: {origin, capture_end}

  # Time since the capture's first request, as the build timeline labels it,
  # with the decimals that tell the ticks of a `span` long window apart.
  defp offset(ms, _span) when ms < 1000, do: "#{ms} ms"

  defp offset(ms, span) do
    decimals =
      cond do
        span < 300 -> 3
        span < 3000 or ms < 10_000 -> 2
        true -> 1
      end

    if ms < 60_000,
      do: "#{:erlang.float_to_binary(ms / 1000, decimals: decimals)} s",
      else: "#{div(ms, 60_000)}m #{:erlang.float_to_binary(rem(ms, 60_000) / 1000, decimals: decimals)}s"
  end

  defp bar_kind(%{state: "pending"}), do: "pending"
  defp bar_kind(request), do: if(failed?(request), do: "failed", else: kind(request))

  @doc """
  A request as a cURL command, with the headers and body it was recorded with.
  The recorded app chose all of them, so each is quoted for the shell, and the
  body is `--data-raw`, which doesn't read a file when it starts with `@`. The
  URL comes last, after `--`, so curl doesn't read one starting with `-` as an
  option.
  """
  def curl(request) do
    headers =
      Enum.map(request[:request_headers] || [], fn %{name: name, value: value} ->
        " -H #{shell_quote("#{name}: #{value}")}"
      end)

    body =
      case request[:request_body] do
        %{base64: base64} -> " --data-raw #{shell_quote(Base.decode64!(base64))}"
        _ -> ""
      end

    "curl -X #{shell_quote(request.method)}" <> Enum.join(headers) <> body <> " -- #{shell_quote(request.url)}"
  end

  defp shell_quote(value), do: "'" <> String.replace(value, "'", ~S('\'')) <> "'"

  def duration(nil), do: "…"
  def duration(ms) when ms >= 1000, do: "#{:erlang.float_to_binary(ms / 1000, decimals: 1)} s"
  def duration(ms), do: "#{ms} ms"

  def bytes(nil), do: nil
  def bytes(bytes), do: ByteFormatter.format_bytes(bytes)

  def clock(%DateTime{} = at), do: Calendar.strftime(at, "%H:%M:%S")
  def clock(_at), do: ""

  @doc "The path and query of a URL, which the list shows beside its host."
  def path(url) do
    case URI.parse(url) do
      %URI{path: path, query: nil} -> path || "/"
      %URI{path: path, query: query} -> "#{path || "/"}?#{query}"
    end
  end

  def host(url), do: URI.parse(url).host

  # A body as text when it reads as UTF-8, up to what the page shows.
  defp body_text(%{base64: base64}) do
    raw = Base.decode64!(base64)
    shown = binary_part(raw, 0, min(byte_size(raw), @max_shown_body))
    if String.valid?(shown), do: {:text, shown, byte_size(raw) > @max_shown_body}, else: :binary
  end

  attr :requests, :list, required: true
  attr :visible, :list, required: true
  attr :waterfall, :map, default: nil
  attr :state, :atom, required: true
  attr :paused, :boolean, required: true
  attr :full, :boolean, required: true
  attr :filter, :string, required: true
  attr :kind, :string, required: true
  attr :limit, :integer, required: true
  attr :selected, :any, required: true
  attr :detail_tab, :string, required: true
  attr :can_manage, :boolean, required: true
  attr :exporting, :boolean, required: true

  def network_card(assigns) do
    failed = Enum.count(assigns.visible, &failed?/1)
    assigns = assign(assigns, failed: failed)

    ~H"""
    <.card
      id="simulator-network-card"
      title={dgettext("dashboard_sandboxes", "Requests")}
      icon="world"
      phx-hook="SimulatorNetwork"
    >
      <:actions :if={@state == :ready}>
        <span data-part="connection" data-state={if @paused, do: "paused", else: "streaming"}>
          <span data-part="dot"></span>
          <span data-part="connection-label">
            {if @paused,
              do: dgettext("dashboard_sandboxes", "Paused"),
              else: dgettext("dashboard_sandboxes", "Capturing")}
          </span>
        </span>
        <.button
          :if={@can_manage}
          id="simulator-network-har"
          variant="secondary"
          size="medium"
          icon_only
          aria-label={dgettext("dashboard_sandboxes", "Download HAR")}
          title={dgettext("dashboard_sandboxes", "Download HAR")}
          phx-click="network_har"
          disabled={@exporting or @requests == []}
        >
          <.icon name="download" />
        </.button>
        <.button
          :if={@can_manage}
          id="simulator-network-clear"
          variant="secondary"
          size="medium"
          icon_only
          aria-label={dgettext("dashboard_sandboxes", "Clear")}
          title={dgettext("dashboard_sandboxes", "Clear")}
          phx-click="network_clear"
          disabled={@requests == []}
        >
          <.icon name="trash" />
        </.button>
        <.button
          :if={@can_manage}
          id="simulator-network-pause"
          variant="secondary"
          size="medium"
          icon_only
          aria-label={
            if @paused,
              do: dgettext("dashboard_sandboxes", "Resume capture"),
              else: dgettext("dashboard_sandboxes", "Pause capture")
          }
          title={
            if @paused,
              do: dgettext("dashboard_sandboxes", "Resume capture"),
              else: dgettext("dashboard_sandboxes", "Pause capture")
          }
          phx-click="network_pause"
          phx-value-paused={to_string(not @paused)}
        >
          <.icon name={if @paused, do: "player_play", else: "player_pause"} />
        </.button>
      </:actions>
      <.card_section data-part="net-section">
        <p :if={@state == :loading} data-part="net-empty">
          {dgettext("dashboard_sandboxes", "Loading requests…")}
        </p>
        <p :if={@state == :unavailable} id="simulator-network-unavailable" data-part="net-empty">
          {dgettext(
            "dashboard_sandboxes",
            "This simulator doesn't record network requests. iOS simulators created on an up-to-date host do; Android emulators don't yet."
          )}
        </p>
        <p :if={@state == :forbidden} id="simulator-network-forbidden" data-part="net-empty">
          {dgettext("dashboard_sandboxes", "You don't have access to this simulator's Mac.")}
        </p>
        <p :if={@state == :error} data-part="net-empty">
          {dgettext("dashboard_sandboxes", "Couldn't read the requests. Trying again…")}
        </p>
        <%= if @state == :ready do %>
          <%= if @selected do %>
            <.detail request={@selected} tab={@detail_tab} full={@full} can_manage={@can_manage} />
          <% else %>
            <div :if={@can_manage} data-part="net-toggle">
              <.toggle
                id="simulator-network-full"
                label={dgettext("dashboard_sandboxes", "Record headers and bodies")}
                checked={@full}
                data-on-checked-change="network_full"
              />
              <.tooltip
                id="simulator-network-full-tooltip"
                size="large"
                title={dgettext("dashboard_sandboxes", "Record headers and bodies")}
                description={
                  dgettext(
                    "dashboard_sandboxes",
                    "For new requests, besides method, URL, status, timing and size. Authorization and cookies stay hidden."
                  )
                }
              >
                <:trigger :let={attrs}>
                  <button
                    {attrs}
                    type="button"
                    aria-label={dgettext("dashboard_sandboxes", "About recording headers and bodies")}
                  >
                    <.alert_circle />
                  </button>
                </:trigger>
              </.tooltip>
            </div>
            <form
              id="simulator-network-filter-form"
              phx-change="network_filter"
              phx-submit="network_filter"
              data-part="net-toolbar"
            >
              <label data-part="net-search">
                <.icon name="search" />
                <input
                  id="simulator-network-filter"
                  type="text"
                  name="filter"
                  value={@filter}
                  placeholder={dgettext("dashboard_sandboxes", "Filter by URL")}
                  phx-debounce="200"
                  autocomplete="off"
                />
              </label>
            </form>
            <div data-part="net-chips">
              <button
                :for={kind <- kinds()}
                type="button"
                data-part="net-chip"
                data-selected={@kind == kind && "true"}
                phx-click="network_kind"
                phx-value-kind={kind}
              >
                {kind_label(kind)}<span :if={kind == "failed" and @failed > 0}>{@failed}</span>
              </button>
              <%!-- The zoomed window filters the list like the chips, so it shows as one you can remove. --%>
              <.tag
                :if={@waterfall && @waterfall.focused?}
                id="simulator-network-range"
                data-part="net-range-tag"
                icon="clock_hour_4"
                label={@waterfall.label}
                dismissible
                on_dismiss="network_range_clear"
                title={
                  dgettext(
                    "dashboard_sandboxes",
                    "Double-click the timeline or press Home to show everything"
                  )
                }
              />
            </div>
            <div
              :if={@waterfall}
              id="simulator-network-waterfall"
              data-part="net-waterfall"
              data-origin={@waterfall.origin}
              data-from={@waterfall.from}
              data-to={@waterfall.to}
              title={dgettext("dashboard_sandboxes", "Drag to zoom into a time range")}
              tabindex="0"
              role="group"
              aria-label={
                dgettext(
                  "dashboard_sandboxes",
                  "Request timeline. Drag across a time range to focus. Press Escape to cancel a drag, and Home or double-click to reset."
                )
              }
            >
              <div
                :for={mark <- @waterfall.marks}
                data-part="net-wf-mark"
                data-label={mark.label}
                data-left={mark.left}
                style={"left: #{mark.left}%;"}
              >
              </div>
              <div
                data-part="net-wf-lanes"
                style={"height: #{@waterfall.lanes * @waterfall.lane_height + 4}px;"}
              >
                <span
                  :for={bar <- @waterfall.bars}
                  data-part="net-wf-bar"
                  data-request={bar.id}
                  data-kind={bar.kind}
                  style={"left: min(#{bar.left}%, 100% - 4px); width: #{bar.width}%; top: #{bar.lane * @waterfall.lane_height + 2}px; height: #{@waterfall.bar_height}px;"}
                ></span>
              </div>
              <div data-part="net-wf-axis">
                <span :for={tick <- @waterfall.ticks}>{tick.label}</span>
              </div>
              <%!-- Ignored, so the 2 s poll's re-render can't end a drag or hide the cursor. --%>
              <div
                id="simulator-network-wf-cursor"
                phx-update="ignore"
                data-part="net-wf-cursor"
                aria-hidden="true"
                hidden
              >
                <div data-part="net-wf-cursor-line"></div>
                <span data-part="net-wf-cursor-time"></span>
              </div>
              <div
                id="simulator-network-wf-selection"
                phx-update="ignore"
                data-part="net-wf-selection"
                hidden
              >
                <span data-part="net-wf-duration"></span>
              </div>
            </div>
            <p :if={@requests == []} id="simulator-network-empty" data-part="net-empty">
              {if @paused,
                do: dgettext("dashboard_sandboxes", "Recording is paused."),
                else:
                  dgettext(
                    "dashboard_sandboxes",
                    "No requests yet. Requests the simulator's apps make through URLSession show up here as they happen."
                  )}
            </p>
            <ol
              id="simulator-network-list"
              phx-hook="SimulatorFeed"
              data-more-event="show_more_requests"
              data-part="net-list"
              data-has-more={length(@visible) > @limit && "true"}
            >
              <li
                :for={request <- Enum.take(@visible, @limit)}
                id={"simulator-network-#{request.id}"}
                data-part="net-row"
                data-failed={failed?(request) && "true"}
                phx-click="network_select"
                phx-value-id={request.id}
              >
                <div data-part="net-row-main">
                  <span data-part="net-method">{request.method}</span>
                  <span data-part="net-path" title={request.url}>{path(request.url)}</span>
                  <.status request={request} />
                </div>
                <div data-part="net-row-meta">
                  <span>{host(request.url)}</span>
                  <span>{duration(request.duration_ms)}</span>
                  <span :if={request.response_bytes}>{bytes(request.response_bytes)}</span>
                  <time datetime={request.started_at && DateTime.to_iso8601(request.started_at)}>
                    {clock(request.started_at)}
                  </time>
                </div>
              </li>
            </ol>
            <%!-- The SimulatorFeed hook shows it, so LiveView leaves it alone. --%>
            <div id="simulator-network-more" phx-update="ignore" data-part="feed-more">
              <.button
                type="button"
                variant="secondary"
                size="medium"
                label={dgettext("dashboard_sandboxes", "Show more")}
                data-part="feed-show-more"
                hidden
              />
            </div>
            <p
              :if={length(@visible) >= max_requests()}
              id="simulator-network-limit"
              data-part="net-limit"
            >
              {dgettext(
                "dashboard_sandboxes",
                "Showing the latest 1,000 requests"
              )}
            </p>
          <% end %>
        <% end %>
      </.card_section>
    </.card>
    """
  end

  defp kind_label("all"), do: dgettext("dashboard_sandboxes", "All")
  defp kind_label("api"), do: dgettext("dashboard_sandboxes", "API")
  defp kind_label("img"), do: dgettext("dashboard_sandboxes", "Img")
  defp kind_label("doc"), do: dgettext("dashboard_sandboxes", "Doc")
  defp kind_label("failed"), do: dgettext("dashboard_sandboxes", "Failed")

  attr :request, :map, required: true

  defp status(%{request: %{state: "pending"}} = assigns) do
    ~H"""
    <span data-part="net-pending">
      <span data-part="spinner"></span>{dgettext("dashboard_sandboxes", "Pending")}
    </span>
    """
  end

  defp status(%{request: %{state: "failed"}} = assigns) do
    ~H"""
    <.badge
      label={@request.error || dgettext("dashboard_sandboxes", "Failed")}
      title={@request.error}
      color="destructive"
      style="light-fill"
      size="small"
    />
    """
  end

  defp status(assigns) do
    ~H"""
    <.badge
      label={to_string(@request.status || "—")}
      color={
        cond do
          failed?(@request) -> "destructive"
          is_integer(@request.status) and @request.status >= 300 -> "neutral"
          true -> "success"
        end
      }
      style="light-fill"
      size="small"
    />
    """
  end

  attr :request, :map, required: true
  attr :tab, :string, required: true
  attr :full, :boolean, required: true
  attr :can_manage, :boolean, required: true

  defp detail(%{request: :loading} = assigns) do
    ~H"""
    <p data-part="net-empty">{dgettext("dashboard_sandboxes", "Loading the request…")}</p>
    """
  end

  defp detail(assigns) do
    ~H"""
    <div id="simulator-network-detail" data-part="net-detail">
      <div data-part="net-detail-top">
        <.button
          type="button"
          variant="secondary"
          size="medium"
          label={dgettext("dashboard_sandboxes", "All requests")}
          phx-click="network_back"
        >
          <:icon_left><.icon name="arrow_left" /></:icon_left>
        </.button>
        <.button
          id="simulator-network-curl"
          type="button"
          variant="secondary"
          size="medium"
          label={dgettext("dashboard_sandboxes", "Copy as cURL")}
          phx-hook="Clipboard"
          data-clipboard-value={curl(@request)}
        >
          <:icon_left><.icon name="copy" /></:icon_left>
        </.button>
      </div>
      <div data-part="net-detail-title">
        <span data-part="net-method">{@request.method}</span>
        <span data-part="net-url">{@request.url}</span>
      </div>
      <div data-part="net-detail-badges">
        <.status request={@request} />
        <.badge
          :if={@request.duration_ms}
          label={duration(@request.duration_ms)}
          color="neutral"
          style="light-fill"
          size="small"
        />
        <.badge
          :if={@request.response_bytes}
          label={bytes(@request.response_bytes)}
          color="neutral"
          style="light-fill"
          size="small"
        />
        <.badge
          :if={@request.mime_type}
          label={@request.mime_type}
          color="neutral"
          style="light-fill"
          size="small"
        />
        <.badge label={@request.app_id} color="neutral" style="light-fill" size="small" />
      </div>
      <%= if @request.headers_and_bodies do %>
        <.tab_menu_horizontal data-part="net-tabs">
          <.tab_menu_horizontal_item
            :for={{tab, label} <- detail_tabs()}
            label={label}
            selected={@tab == tab}
            phx-click="network_detail_tab"
            phx-value-tab={tab}
          />
        </.tab_menu_horizontal>
        <%= case @tab do %>
          <% "request" -> %>
            <.body body={@request.request_body} />
          <% "response" -> %>
            <.body body={@request.response_body} />
          <% "timing" -> %>
            <.timing timing={@request.timing} />
          <% _ -> %>
            <h4 data-part="net-subhead">{dgettext("dashboard_sandboxes", "Request headers")}</h4>
            <.headers headers={@request.request_headers} />
            <h4 data-part="net-subhead">{dgettext("dashboard_sandboxes", "Response headers")}</h4>
            <.headers headers={@request.response_headers} />
        <% end %>
      <% else %>
        <h4 data-part="net-subhead">{dgettext("dashboard_sandboxes", "Timing")}</h4>
        <.timing timing={@request.timing} />
        <div data-part="net-off-note">
          <.icon name="info_circle" />
          <div>
            <strong>{dgettext("dashboard_sandboxes", "Headers and bodies weren't recorded.")}</strong>
            {dgettext("dashboard_sandboxes", "Turn on recording to keep them for new requests.")}
          </div>
          <.button
            :if={@can_manage and not @full}
            type="button"
            variant="secondary"
            size="medium"
            label={dgettext("dashboard_sandboxes", "Turn on")}
            phx-click="network_full"
            phx-value-checked="true"
          />
        </div>
      <% end %>
    </div>
    """
  end

  defp detail_tabs do
    [
      {"headers", dgettext("dashboard_sandboxes", "Headers")},
      {"request", dgettext("dashboard_sandboxes", "Request")},
      {"response", dgettext("dashboard_sandboxes", "Response")},
      {"timing", dgettext("dashboard_sandboxes", "Timing")}
    ]
  end

  attr :headers, :list, default: nil

  defp headers(assigns) do
    ~H"""
    <dl :if={@headers not in [nil, []]} data-part="net-kv">
      <div :for={header <- @headers}>
        <dt>{header.name}</dt>
        <dd>
          <.badge
            :if={header.value == "[hidden]"}
            label={dgettext("dashboard_sandboxes", "Hidden")}
            color="neutral"
            style="light-fill"
            size="small"
          />
          <span :if={header.value != "[hidden]"}>{header.value}</span>
        </dd>
      </div>
    </dl>
    <p :if={@headers in [nil, []]} data-part="net-empty">
      {dgettext("dashboard_sandboxes", "None.")}
    </p>
    """
  end

  attr :body, :map, default: nil

  defp body(%{body: nil} = assigns) do
    ~H"""
    <p data-part="net-empty">{dgettext("dashboard_sandboxes", "No body.")}</p>
    """
  end

  defp body(assigns) do
    assigns = assign(assigns, shown: body_text(assigns.body))

    ~H"""
    <%= case @shown do %>
      <% {:text, text, cut?} -> %>
        <pre data-part="net-body">{text}</pre>
        <p :if={cut? or @body.truncated} data-part="net-empty">
          {dgettext(
            "dashboard_sandboxes",
            "Showing the start of a %{size} body. The HAR file has up to 1 MB of it.",
            size: bytes(@body.size)
          )}
        </p>
      <% :binary -> %>
        <p data-part="net-empty">
          {dgettext("dashboard_sandboxes", "Binary body, %{size}. Download the HAR file to see it.",
            size: bytes(@body.size)
          )}
        </p>
    <% end %>
    """
  end

  attr :timing, :map, default: nil

  defp timing(assigns) do
    phases =
      for {phase, label} <- [
            dns: "DNS",
            connect: dgettext("dashboard_sandboxes", "Connect"),
            tls: "TLS",
            send: dgettext("dashboard_sandboxes", "Send"),
            wait: dgettext("dashboard_sandboxes", "Waiting"),
            receive: dgettext("dashboard_sandboxes", "Download")
          ],
          ms = (assigns.timing || %{})[phase],
          is_integer(ms),
          do: {label, ms}

    total = phases |> Enum.map(&elem(&1, 1)) |> Enum.sum() |> max(1)

    {rows, _offset} =
      Enum.map_reduce(phases, 0, fn {label, ms}, offset ->
        {%{label: label, ms: ms, left: offset / total * 100, width: max(ms / total * 100, 1.0)}, offset + ms}
      end)

    assigns = assign(assigns, rows: rows)

    ~H"""
    <div :if={@rows != []} data-part="net-timing">
      <div :for={row <- @rows} data-part="net-timing-row">
        <span>{row.label}</span>
        <span data-part="net-bar">
          <span style={"left: #{Float.round(row.left, 2)}%; width: #{Float.round(row.width, 2)}%;"}></span>
        </span>
        <span>{duration(row.ms)}</span>
      </div>
    </div>
    <p :if={@rows == []} data-part="net-empty">
      {dgettext(
        "dashboard_sandboxes",
        "No timing: the request reused a connection or got no response."
      )}
    </p>
    """
  end
end
