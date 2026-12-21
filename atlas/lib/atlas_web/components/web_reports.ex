defmodule AtlasWeb.WebReports do
  @moduledoc "Website and journey breakdowns from the same aggregate reports exposed over MCP."
  use Phoenix.Component
  use Gettext, backend: AtlasWeb.Gettext
  use Noora

  def traffic(report, {first, last}) do
    by_day = Enum.group_by(report.series, & &1.date)
    starts = Map.new(report.sites, &{&1.site, &1.visitors_since && DateTime.to_date(&1.visitors_since)})
    earliest = starts |> Map.values() |> Enum.reject(&is_nil/1) |> Enum.min(Date, fn -> nil end)

    coverage =
      cond do
        not tracked?(earliest, last) -> :unavailable
        full_coverage?(report.sites, first) -> :full
        true -> :partial
      end

    daily =
      for date <- Date.range(first, last) do
        by_day |> Map.get(date, []) |> totals(tracked?(earliest, date)) |> Map.put(:date, Date.to_iso8601(date))
      end

    previous = previous_totals(report.sites, Date.add(first, -length(daily)))

    pages =
      for page <- report.pages do
        if tracked?(starts[page.site], last), do: page, else: %{page | visitors: nil}
      end

    report
    |> Map.merge(totals(report.sites, coverage != :unavailable))
    |> Map.merge(%{daily: daily, previous: previous, visitor_coverage: coverage, pages: pages})
  end

  defp previous_totals(sites, start) do
    if Enum.all?(sites, & &1.comparable) do
      %{
        pageviews: sum(sites, :previous_pageviews),
        visits: sum(sites, :previous_visits),
        visitors: if(full_coverage?(sites, start), do: sum(sites, :previous_visitors))
      }
    end
  end

  defp tracked?(start, date), do: not is_nil(start) and Date.compare(start, date) != :gt

  defp full_coverage?(sites, first) do
    midnight = DateTime.new!(first, ~T[00:00:00])
    Enum.all?(sites, &(&1.visitors_since && DateTime.compare(&1.visitors_since, midnight) != :gt))
  end

  defp totals(rows, tracked?),
    do: %{
      pageviews: sum(rows, :pageviews),
      visits: sum(rows, :visits),
      visitors: if(tracked?, do: sum(rows, :visitors))
    }

  defp sum(rows, key), do: Enum.sum_by(rows, &Map.fetch!(&1, key))

  def summary(assigns) do
    ~H"""
    <.card_section>
      <%= cond do %>
        <% is_nil(@report) -> %>
          <p role="status">{gettext("Loading journeys…")}</p>
        <% @report.sites == [] -> %>
          <p>{gettext("No visits in this period")}</p>
        <% true -> %>
          <dl data-part="stats">
            <div :for={
              {key, label} <- [
                visits: gettext("Visits"),
                visitor_days: gettext("Visitor-days"),
                single_page_visits: gettext("Single-page visits")
              ]
            }>
              <dt>{label}</dt>
              <dd>{format(sum(@report.sites, key))}</dd>
            </div>
          </dl>
      <% end %>
    </.card_section>
    """
  end

  def rankings(%{action: :website} = assigns) do
    ~H"""
    <.ranking
      id="pages"
      title={gettext("Top pages")}
      rows={@report.pages}
      columns={[
        path: gettext("Page"),
        pageviews: gettext("Pageviews"),
        visits: gettext("Visits"),
        visitors: gettext("Visitor-days")
      ]}
    />
    <.ranking
      id="referrers"
      title={gettext("Referrers")}
      rows={@report.referrers}
      columns={[referrer_host: gettext("Referrer"), visits: gettext("Visits")]}
    />
    <.ranking
      id="campaigns"
      title={gettext("Campaigns")}
      rows={@report.campaigns}
      columns={[
        campaign: gettext("Campaign"),
        source: gettext("Source"),
        medium: gettext("Medium"),
        content: gettext("Content"),
        visits: gettext("Visits")
      ]}
    />
    <.ranking
      :if={@report.agent_reads}
      id="agents"
      title={gettext("Verified agent reads")}
      rows={@report.agent_reads.agents}
      columns={[
        agent: gettext("Agent"),
        category: gettext("Category"),
        reads: gettext("Reads"),
        pages: gettext("Pages")
      ]}
    />
    """
  end

  def rankings(%{action: :journeys} = assigns) do
    ~H"""
    <.card
      :if={@report.sites != [] and @report.entry_pages == []}
      title={gettext("Entry pages")}
      icon="world"
    >
      <.card_section>
        <p>{gettext("No entry page reached five visits in this period.")}</p>
      </.card_section>
    </.card>
    <.ranking
      id="entry-pages"
      title={gettext("Entry pages")}
      rows={@report.entry_pages}
      columns={[
        path: gettext("Page"),
        visits: gettext("Visits"),
        single_page_visits: gettext("Single-page visits")
      ]}
    />
    <.ranking
      id="transitions"
      title={gettext("Page transitions")}
      rows={@report.transitions}
      columns={[from: gettext("From"), to: gettext("To"), visits: gettext("Visits")]}
    />
    <.ranking
      id="paths"
      title={gettext("Most common journeys")}
      rows={@report.paths}
      columns={[pages: gettext("First four pages"), visits: gettext("Visits")]}
    />
    <.ranking
      id="exits"
      title={gettext("Page exits")}
      rows={@report.pages}
      columns={[path: gettext("Page"), visits: gettext("Visits"), exits: gettext("Exits")]}
    />
    <.ranking
      :if={@report.conversions}
      id="conversions"
      title={gettext("Conversions by page · whole weeks")}
      rows={@report.conversions.rows}
      columns={[path: gettext("Page"), kind: gettext("Action"), conversions: gettext("Conversions")]}
    />
    """
  end

  defp ranking(assigns) do
    ~H"""
    <.card :if={@rows != []} title={@title} icon="world">
      <.card_section data-part="tool-rows">
        <.table
          id={"web-#{@id}"}
          rows={Enum.with_index(@rows)}
          row_key={fn {_, index} -> to_string(index) end}
        >
          <:col
            :let={{row, _}}
            :for={{key, label} <- [{:site, gettext("Site")} | @columns]}
            label={label}
          >
            <.text_cell label={format(Map.fetch!(row, key))} />
          </:col>
        </.table>
      </.card_section>
    </.card>
    """
  end

  defp format(value) when is_list(value), do: Enum.join(value, " → ")

  defp format(value) when is_integer(value),
    do: value |> Integer.to_string() |> String.replace(~r/\B(?=(\d{3})+(?!\d))/, ",")

  defp format(value) when value in [nil, ""], do: "—"
  defp format(value), do: value
end
