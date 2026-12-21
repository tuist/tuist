/**
 * ECharts set up the way Noora's Chart hook sets it up (`noora/js/Chart.js`):
 * Noora's chart colors, Inter, the dashboard's grid lines and tooltip. Only
 * the chart types the cards use are bundled.
 */
import * as echarts from "echarts/core";
import { BarChart, LineChart, SunburstChart } from "echarts/charts";
import { GridComponent, TooltipComponent } from "echarts/components";
import { CanvasRenderer } from "echarts/renderers";
import { chartTooltip, nooraColor, onThemeChange } from "./shared";

echarts.use([BarChart, LineChart, SunburstChart, GridComponent, TooltipComponent, CanvasRenderer]);

export type ChartOption = echarts.EChartsCoreOption;

/** Mounts a chart into `container` and redraws it on theme and size changes. `option` reads colors when it runs. */
export function mountChart(container: HTMLElement, option: () => ChartOption): { update: () => void } {
  let chart: echarts.ECharts | null = null;
  const draw = () => {
    chart?.dispose();
    chart = echarts.init(container, null, { renderer: "canvas" });
    const own = option();
    chart.setOption({
      textStyle: { fontFamily: "Inter Variable, Inter, sans-serif" },
      ...own,
      // Merged, not replaced: a card's own tooltip (its trigger and formatter)
      // keeps Noora's frameless look and stays inside the card's iframe.
      tooltip: {
        ...((own.tooltip as object | undefined) ?? {}),
        confine: true,
        backgroundColor: "transparent",
        borderColor: "transparent",
        borderWidth: 0,
        padding: 0,
        extraCssText: "box-shadow: none",
      },
    });
  };
  onThemeChange(draw);
  new ResizeObserver(() => chart?.resize()).observe(container);
  requestAnimationFrame(draw);
  return { update: draw };
}

/** The dashboard's value and category axes. */
export function axes(opts: {
  dates: string[];
  formatValue: (v: number) => string;
  formatDate: (d: string) => string;
  bars?: boolean;
  max?: number;
}) {
  const label = nooraColor("noora-surface-label-secondary");
  return {
    grid: { left: 8, right: 8, top: 12, bottom: 8, containLabel: true },
    xAxis: {
      type: "category",
      boundaryGap: opts.bars ?? false,
      data: opts.dates,
      axisLine: { show: false },
      axisTick: { show: false },
      axisLabel: {
        color: label,
        formatter: opts.formatDate,
        customValues: opts.dates.length ? [0, opts.dates.length - 1] : [],
        padding: [8, 0, 0, 0],
      },
    },
    yAxis: {
      type: "value",
      min: 0,
      max: opts.max,
      splitNumber: 3,
      splitLine: { lineStyle: { color: nooraColor("noora-chart-lines") } },
      axisLabel: { color: label, formatter: opts.formatValue },
    },
  };
}

/** One line over dates, as the dashboard's analytics cards chart their selected widget. */
export function mountLineChart(
  container: HTMLElement,
  opts: {
    name: string;
    dates: string[];
    values: (number | null)[];
    token: string;
    format: (v: number) => string;
    max?: number;
  },
) {
  const shortDate = (d: string) => new Date(d).toLocaleDateString(undefined, { day: "numeric", month: "short" });
  const longDate = (d: string) =>
    new Date(d).toLocaleDateString(undefined, { day: "numeric", month: "short", year: "numeric" });
  return mountChart(container, () => {
    const color = nooraColor(opts.token);
    return {
      ...axes({ dates: opts.dates, formatValue: opts.format, formatDate: shortDate, max: opts.max }),
      tooltip: {
        trigger: "axis",
        formatter: (params: { dataIndex: number }[]) =>
          chartTooltip(longDate(opts.dates[params[0].dataIndex]), [
            {
              color,
              label: opts.name,
              value:
                opts.values[params[0].dataIndex] === null ? "No data" : opts.format(opts.values[params[0].dataIndex]!),
            },
          ]),
      },
      series: [
        {
          name: opts.name,
          type: "line",
          data: opts.values,
          color,
          showSymbol: false,
          smooth: 0.1,
          lineStyle: { width: 2 },
        },
      ],
    };
  });
}
