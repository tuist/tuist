/**
 * ECharts set up the way Noora's Chart hook sets it up (`noora/js/Chart.js`):
 * Noora's chart colors, Inter, the dashboard's grid lines and tooltip. Only
 * the chart types the cards use are bundled.
 */
import * as echarts from "echarts/core";
import { BarChart, LineChart, SunburstChart } from "echarts/charts";
import { GridComponent, TooltipComponent } from "echarts/components";
import { CanvasRenderer } from "echarts/renderers";
import { nooraColor, onThemeChange } from "./shared";

echarts.use([BarChart, LineChart, SunburstChart, GridComponent, TooltipComponent, CanvasRenderer]);

export type ChartOption = echarts.EChartsCoreOption;

/** Mounts a chart into `container` and redraws it on theme and size changes. `option` reads colors when it runs. */
export function mountChart(container: HTMLElement, option: () => ChartOption): { update: () => void } {
  let chart: echarts.ECharts | null = null;
  const draw = () => {
    chart?.dispose();
    chart = echarts.init(container, null, { renderer: "canvas" });
    chart.setOption({
      textStyle: { fontFamily: "Inter Variable, Inter, sans-serif" },
      tooltip: {
        backgroundColor: "transparent",
        borderColor: "transparent",
        padding: 0,
        extraCssText: "box-shadow: none",
      },
      ...option(),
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
