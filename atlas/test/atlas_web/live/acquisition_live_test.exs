defmodule AtlasWeb.AcquisitionLiveTest do
  use AtlasWeb.ConnCase, async: true

  import Mimic
  import Phoenix.LiveViewTest

  alias Atlas.TuistAcquisition

  @render_async_timeout 1_000

  setup :set_mimic_from_context
  setup :verify_on_exit!

  defp funnel(source) do
    channels = [
      %{
        source: "chatgpt.com",
        medium: "",
        campaign: "hub",
        content: "ad-42",
        landings: 1200,
        signups: 30,
        runner_activations: 2,
        simulator_activations: 4,
        customers: 3
      },
      %{
        source: "",
        medium: "",
        campaign: "",
        content: "",
        landings: 0,
        signups: 90,
        runner_activations: 1,
        simulator_activations: 0,
        customers: 6
      }
    ]

    channels = if source, do: Enum.filter(channels, &(&1.source == source)), else: channels
    series = [{~D[2026-09-01], 1}, {~D[2026-09-02], 2}]

    {:ok,
     %{
       granularity: :day,
       channels: channels,
       totals: %{
         landings: 1200,
         signups: 120,
         attributed_signups: 30,
         runner_activations: 3,
         simulator_activations: 4,
         customers: 9
       },
       previous: %{
         landings: 1000,
         signups: 0,
         attributed_signups: 30,
         runner_activations: 0,
         simulator_activations: 1,
         customers: 9
       },
       sources: ["chatgpt.com", "newsletter"],
       campaigns: [
         %{
           campaign: "hub",
           sources: ["chatgpt.com"],
           ads: ["ad-42"],
           landings: 1200,
           signups: 30,
           runner_activations: 2,
           simulator_activations: 4,
           customers: 3
         }
       ],
       effectiveness: %{
         signup_rate: 0.025,
         customer_rate: 0.1,
         landings_per_customer: 400.0,
         median_days_to_subscribe: 2,
         mean_days_to_subscribe: 2.0,
         plans: %{"enterprise" => 1},
         first_active_on: ~D[2026-09-01],
         last_active_on: ~D[2026-09-02],
         top_source: "chatgpt.com",
         top_ad: "ad-42"
       },
       subscriptions: [
         %{
           account: "acme-mobile",
           plan: "enterprise",
           status: "past_due",
           subscribed_on: ~D[2026-09-03],
           signed_up_on: ~D[2026-09-01],
           source: "chatgpt.com",
           medium: "",
           campaign: "hub",
           content: "ad-42"
         }
       ],
       series: %{
         landings: series,
         signups: series,
         attributed_signups: series,
         runner_activations: series,
         simulator_activations: series,
         customers: series
       }
     }}
  end

  test "overview shows headline metrics and campaigns without detailed reports", %{conn: conn} do
    stub(TuistAcquisition, :funnel, fn _range, opts -> funnel(opts[:source]) end)
    {conn, _user} = log_in_user(conn)
    {:ok, view, _html} = live(conn, ~p"/commercial/gtm/acquisition")
    render_async(view, @render_async_timeout)

    assert has_element?(view, "#acquisition-widget-landings [data-part='value']", "1,200")
    assert has_element?(view, "#acquisition-widget-signups [data-part='value']", "120")
    assert has_element?(view, "#acquisition-widget-runner-activations [data-part='value']", "3")
    assert has_element?(view, "#acquisition-widget-customers [data-part='value']", "9")
    refute has_element?(view, "#acquisition-widget-attributed-signups, #acquisition-widget-simulator-activations")
    assert has_element?(view, "[id^='acquisition-chart-landings-']")
    assert has_element?(view, "#acquisition-widget-landings", "20")
    assert has_element?(view, "#acquisition-source-label-portal", "Any")
    assert has_element?(view, "#acquisition-payments")
    assert has_element?(view, "#acquisition-campaigns-table", "hub")
    assert has_element?(view, "#acquisition-campaigns-table", "Runner activations")

    assert has_element?(view, "#acquisition-campaigns-table", "Simulator activations")

    for {alias_metric, widget, names} <- [
          {"attributed_signups", "signups", ["Signups (120)", "Attributed signups (30)"]},
          {"simulator_activations", "runner_activations", ["Runner activations (3)", "Simulator activations (4)"]}
        ] do
      render_patch(view, ~p"/commercial/gtm/acquisition?#{%{widget: alias_metric}}")
      assert has_element?(view, "[phx-value-widget='#{widget}'][aria-pressed='true']")

      for name <- names do
        assert has_element?(view, "[id^='acquisition-chart-#{widget}-'] > [data-part='data']", name)
      end
    end

    for id <-
          ~w(acquisition-channels-table acquisition-subscriptions-table acquisition-paid-accounts acquisition-performance acquisition-costs) do
      refute has_element?(view, "##{id}")
    end
  end

  test "filters by source from the URL and clears the filter", %{conn: conn} do
    test_pid = self()

    stub(TuistAcquisition, :funnel, fn _range, opts ->
      send(test_pid, {:source, opts[:source]})
      funnel(opts[:source])
    end)

    {conn, _user} = log_in_user(conn)
    {:ok, view, _html} = live(conn, ~p"/commercial/gtm/acquisition/channels?source=chatgpt.com")
    render_async(view, @render_async_timeout)

    assert_received {:source, "chatgpt.com"}
    assert has_element?(view, "#acquisition-source-label-portal", "chatgpt.com")
    refute has_element?(view, "#acquisition-channels-table", "Direct or unknown")

    # Noora renders dropdown items in a portal template, which selectors do not reach.
    items = view |> element("#acquisition-source-content-portal") |> render()
    assert items =~ "source=newsletter"

    render_patch(view, ~p"/commercial/gtm/acquisition/channels?source=newsletter")
    render_async(view, @render_async_timeout)
    assert_received {:source, "newsletter"}

    render_patch(view, ~p"/commercial/gtm/acquisition/channels")
    render_async(view, @render_async_timeout)
    assert_received {:source, nil}
  end

  test "searches, filters and sorts the tables through the URL", %{conn: conn} do
    stub(TuistAcquisition, :funnel, fn _range, opts -> funnel(opts[:source]) end)
    {conn, _user} = log_in_user(conn)

    {:ok, view, _html} = live(conn, ~p"/commercial/gtm/acquisition/channels?channels_q=chatgpt")
    render_async(view, @render_async_timeout)
    assert has_element?(view, "#acquisition-channels-table", "chatgpt.com")
    refute has_element?(view, "#acquisition-channels-table", "Direct or unknown")

    view
    |> form("#acquisition-channels-search-form", table_search: %{table: "channels", query: "nothing"})
    |> render_change()

    assert_patch(view, ~p"/commercial/gtm/acquisition/channels?channels_q=nothing")

    {:ok, view, _html} =
      live(
        conn,
        ~p"/commercial/gtm/acquisition/campaigns/hub?filter_subscriptions_plan_op===&filter_subscriptions_plan_val=pro"
      )

    render_async(view, @render_async_timeout)
    assert has_element?(view, "#acquisition-subscriptions-active-filters")
    refute has_element?(view, "#acquisition-subscriptions-table", "acme-mobile")

    {:ok, view, _html} =
      live(conn, ~p"/commercial/gtm/acquisition/channels?channels_sort_by=landings&channels_sort_order=asc")

    render_async(view, @render_async_timeout)
    html = view |> element("#acquisition-channels-table") |> render()
    assert :binary.match(html, "Direct or unknown") < :binary.match(html, "chatgpt.com")
  end

  test "lists campaigns and opens a campaign's page with its effectiveness", %{conn: conn} do
    test_pid = self()

    stub(TuistAcquisition, :funnel, fn _range, opts ->
      send(test_pid, {:campaign, opts[:campaign]})
      funnel(opts[:source])
    end)

    {conn, _user} = log_in_user(conn)
    {:ok, view, _html} = live(conn, ~p"/commercial/gtm/acquisition")
    render_async(view, @render_async_timeout)
    assert_received {:campaign, nil}
    assert has_element?(view, "#acquisition-campaigns-table", "hub")

    {:ok, view, _html} = live(conn, ~p"/commercial/gtm/acquisition/campaigns/hub?range=last-90-days")
    render_async(view, @render_async_timeout)
    assert_received {:campaign, "hub"}
    assert has_element?(view, "#acquisition-campaign-title", "hub")
    assert has_element?(view, "#acquisition-effectiveness-signup-rate", "2.5%")
    assert has_element?(view, "#acquisition-effectiveness-top-ad", "ad-42")

    for id <-
          ~w(acquisition-performance acquisition-costs acquisition-paid-accounts acquisition-channels-table acquisition-subscriptions-table) do
      assert has_element?(view, "##{id}")
    end

    assert has_element?(view, "#acquisition-subscriptions-table", "acme-mobile")
    refute has_element?(view, "#acquisition-campaigns-table")
  end

  test "page navigation preserves source, dates and each table's state", %{conn: conn} do
    stub(TuistAcquisition, :funnel, fn _range, opts -> funnel(opts[:source]) end)
    {conn, _user} = log_in_user(conn)
    query = "campaigns_page=2&channels_q=chatgpt&end=2026-09-30&range=custom&source=chatgpt.com&start=2026-09-01"
    {:ok, view, _html} = live(conn, "/commercial/gtm/acquisition?" <> query)
    render_async(view, @render_async_timeout)

    view |> element("#acquisition-channels-tab") |> render_click()
    assert_patch(view, "/commercial/gtm/acquisition/channels?" <> query)
    assert has_element?(view, "#acquisition-channels-table", "chatgpt.com")
    assert has_element?(view, "#acquisition-channels-search[value=chatgpt]")

    for id <-
          ~w(acquisition-funnel acquisition-campaigns-table acquisition-payments acquisition-performance acquisition-subscriptions-table) do
      refute has_element?(view, "##{id}")
    end

    view |> element("#acquisition-overview-tab") |> render_click()
    assert_patch(view, "/commercial/gtm/acquisition?" <> query)
    assert has_element?(view, "#acquisition-campaigns-table", "hub")

    campaign_path =
      "/commercial/gtm/acquisition/campaigns/hub?end=2026-09-30&range=custom&source=chatgpt.com&start=2026-09-01"

    assert has_element?(view, "#acquisition-campaigns-table a[data-part=row-link][href='#{campaign_path}']")
    render_patch(view, campaign_path)
    render_async(view, @render_async_timeout)
    view |> element("#acquisition-breadcrumb-overview") |> render_click()
    assert_patch(view, "/commercial/gtm/acquisition?end=2026-09-30&range=custom&source=chatgpt.com&start=2026-09-01")
  end

  test "caps a custom range at a year", %{conn: conn} do
    test_pid = self()

    stub(TuistAcquisition, :funnel, fn range, opts ->
      send(test_pid, {:range, range})
      funnel(opts[:source])
    end)

    {conn, _user} = log_in_user(conn)
    {:ok, view, _html} = live(conn, ~p"/commercial/gtm/acquisition?range=custom&start=2020-01-01&end=2026-09-30")
    render_async(view, @render_async_timeout)

    assert_received {:range, {~D[2025-09-30], ~D[2026-09-30]}}
  end

  test "paginates campaigns and channels independently after sorting and filtering", %{conn: conn} do
    stub(TuistAcquisition, :funnel, fn _range, opts ->
      {:ok, funnel} = funnel(opts[:source])
      [campaign] = funnel.campaigns
      [channel | _] = funnel.channels

      campaigns =
        for index <- 1..23 do
          %{campaign | campaign: "campaign-#{index}", signups: index}
        end

      channels =
        for index <- 1..23 do
          %{channel | source: "source-#{index}", signups: index}
        end

      {:ok, %{funnel | campaigns: campaigns, channels: channels}}
    end)

    {conn, _user} = log_in_user(conn)

    for {table, label, path} <- [
          {"campaigns", "campaign", ~p"/commercial/gtm/acquisition"},
          {"channels", "source", ~p"/commercial/gtm/acquisition/channels"}
        ] do
      {:ok, view, _html} = live(conn, path)
      render_async(view, @render_async_timeout)
      selector = "#acquisition-#{table}-table"

      assert view
             |> element(selector)
             |> render()
             |> LazyHTML.from_fragment()
             |> LazyHTML.query("tbody tr")
             |> Enum.count() == 10

      assert has_element?(view, selector, "#{label}-23")
      refute has_element?(view, selector, "#{label}-13")
      assert has_element?(view, "#acquisition-#{table}-pagination")

      render_patch(view, path <> "?#{table}_page=3")
      assert has_element?(view, selector, "#{label}-3")
      refute has_element?(view, selector, "#{label}-23")

      view
      |> form("#acquisition-#{table}-search-form", table_search: %{table: table, query: "#{label}-23"})
      |> render_change()

      assert_patch(view, path <> "?#{table}_q=#{label}-23")
      assert has_element?(view, selector, "#{label}-23")
      refute has_element?(view, "#acquisition-#{table}-pagination")
    end

    path = ~p"/commercial/gtm/acquisition/channels"
    {:ok, view, _html} = live(conn, path)
    render_async(view, @render_async_timeout)
    render_patch(view, path <> "?filter_channels_source_op===&filter_channels_source_val=source-23&channels_page=99")
    assert has_element?(view, "#acquisition-channels-table", "source-23")
    refute has_element?(view, "#acquisition-channels-pagination")

    {:ok, campaign_view, _html} = live(conn, ~p"/commercial/gtm/acquisition/campaigns/hub?channels_page=3")
    render_async(campaign_view, @render_async_timeout)
    assert has_element?(campaign_view, "#acquisition-channels-table", "source-3")
    refute has_element?(campaign_view, "#acquisition-channels-table", "source-23")
  end

  test "paginates subscriptions and goes back to the first page when the search changes", %{conn: conn} do
    stub(TuistAcquisition, :funnel, fn _range, opts ->
      {:ok, funnel} = funnel(opts[:source])
      [subscription] = funnel.subscriptions

      subscriptions =
        for index <- 1..45 do
          %{subscription | account: "account-#{String.pad_leading("#{index}", 2, "0")}"}
        end

      {:ok, %{funnel | subscriptions: subscriptions}}
    end)

    {conn, _user} = log_in_user(conn)

    for path <- [~p"/commercial/gtm/acquisition/campaigns/hub"] do
      {:ok, view, _html} = live(conn, path <> "?subscriptions_sort_by=subscribed_on")
      render_async(view, @render_async_timeout)

      assert has_element?(view, "#acquisition-subscriptions-table", "account-01")
      refute has_element?(view, "#acquisition-subscriptions-table", "account-21")
      assert has_element?(view, "#acquisition-subscriptions-pagination")

      render_patch(view, path <> "?subscriptions_sort_by=subscribed_on&subscriptions_page=3")
      assert has_element?(view, "#acquisition-subscriptions-table", "account-45")
      refute has_element?(view, "#acquisition-subscriptions-table", "account-01")

      view
      |> form("#acquisition-subscriptions-search-form", table_search: %{table: "subscriptions", query: "account-0"})
      |> render_change()

      assert_patch(view, path <> "?subscriptions_q=account-0&subscriptions_sort_by=subscribed_on")
      refute has_element?(view, "#acquisition-subscriptions-pagination")
    end
  end

  test "says when the Tuist server is not connected", %{conn: conn} do
    stub(TuistAcquisition, :funnel, fn _range, _opts -> {:error, :not_configured} end)
    {conn, _user} = log_in_user(conn)
    {:ok, view, _html} = live(conn, ~p"/commercial/gtm/acquisition")
    render_async(view, @render_async_timeout)

    assert has_element?(view, "#acquisition-widget-landings", "Not connected")
    render_patch(view, ~p"/commercial/gtm/acquisition/channels")
    assert has_element?(view, "#acquisition-channels-table", "Not connected")
  end
end
