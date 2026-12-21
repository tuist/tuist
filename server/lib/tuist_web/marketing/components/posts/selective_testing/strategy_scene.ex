defmodule TuistWeb.Marketing.Components.Posts.SelectiveTesting.StrategyScene do
  @moduledoc """
  Looping scenes for the selective testing strategies post. Every scene is the same
  Noora card: the strategy and the change in the header, the strategy's evidence on
  the left, and the tests it runs or skips on the right, so readers can compare how
  each strategy turns one change into a selection. The animation is CSS only and
  stops at its final frame for readers who prefer reduced motion.
  """
  use TuistWeb, :live_component
  use Noora

  @scenes %{
    "rules" => %{icon: "filter", title: "Rule-based selection"},
    "graph" => %{icon: "schema", title: "Graph-based selection"},
    "static-analysis" => %{icon: "file_text", title: "Static analysis"},
    "file-tracing" => %{icon: "eye", title: "File-access tracing"},
    "coverage" => %{icon: "chart_dots", title: "Coverage-based selection"},
    "predictive" => %{icon: "chart_bar_popular", title: "Predictive test selection"},
    "time-budget" => %{icon: "hourglass", title: "Time-budget selection"}
  }

  def update(assigns, socket), do: {:ok, socket |> assign(assigns) |> assign(Map.fetch!(@scenes, assigns.strategy))}

  def render(assigns) do
    ~H"""
    <figure id={@id} data-part="selective-testing-scene" data-strategy={@strategy}>
      <style :type={TuistWeb.ColocatedCSS}>
        @property --selective-testing-on {
          syntax: "<number>";
          inherits: true;
          initial-value: 0;
        }

        @keyframes selective-testing-step-0 {
          0%, 6% { --selective-testing-on: 0; }
          12%, 90% { --selective-testing-on: 1; }
          97%, 100% { --selective-testing-on: 0; }
        }

        @keyframes selective-testing-step-1 {
          0%, 18% { --selective-testing-on: 0; }
          24%, 90% { --selective-testing-on: 1; }
          97%, 100% { --selective-testing-on: 0; }
        }

        @keyframes selective-testing-step-2 {
          0%, 28% { --selective-testing-on: 0; }
          34%, 90% { --selective-testing-on: 1; }
          97%, 100% { --selective-testing-on: 0; }
        }

        @keyframes selective-testing-step-3 {
          0%, 38% { --selective-testing-on: 0; }
          44%, 90% { --selective-testing-on: 1; }
          97%, 100% { --selective-testing-on: 0; }
        }

        @keyframes selective-testing-step-4 {
          0%, 52% { --selective-testing-on: 0; }
          58%, 90% { --selective-testing-on: 1; }
          97%, 100% { --selective-testing-on: 0; }
        }

        [data-part="selective-testing-scene"] {
          --accent: var(--noora-badge-fill-primary);
          --node-border: var(--noora-surface-border-primary);
          --node-background: var(--noora-surface-background-secondary);
          --row-height: 2rem;
          --row-gap: var(--noora-spacing-3);
          margin: var(--noora-spacing-8) 0;
          color: var(--noora-surface-label-primary);
          font: var(--noora-font-weight-regular) var(--noora-font-body-small);

          & [data-step] {
            --lit-border: color-mix(in oklab, var(--accent) calc(var(--selective-testing-on) * 100%), var(--node-border));
            --lit-background: color-mix(in oklab, var(--accent) calc(var(--selective-testing-on) * 14%), var(--node-background));
            animation: 9s linear infinite;
          }
          & [data-step="0"] { animation-name: selective-testing-step-0; }
          & [data-step="1"] { animation-name: selective-testing-step-1; }
          & [data-step="2"] { animation-name: selective-testing-step-2; }
          & [data-step="3"] { animation-name: selective-testing-step-3; }
          & [data-step="4"] { animation-name: selective-testing-step-4; }

          @media (prefers-reduced-motion: reduce) {
            & [data-step] { animation: none; --selective-testing-on: 1; }
          }

          & [data-part="stage"] {
            display: grid;
            grid-template-columns: minmax(0, 1fr) 14rem;
            gap: var(--noora-spacing-9);
            align-items: start;

            @media (max-width: 640px) {
              grid-template-columns: minmax(0, 1fr);
              gap: var(--noora-spacing-7);
            }
          }

          &[data-rows] [data-part="stage"] { grid-template-columns: minmax(0, 1fr) 14rem; }

          & figcaption {
            margin-top: var(--noora-spacing-4);
            color: var(--noora-surface-label-secondary);
            text-align: center;
          }

          & [data-part="label"] {
            display: flex;
            align-items: end;
            gap: var(--noora-spacing-3);
            height: 1.25rem;
            margin-bottom: var(--noora-spacing-5);
            color: var(--noora-surface-label-secondary);
            font-weight: var(--noora-font-weight-medium);
          }

          & [data-part="rows"] {
            display: grid;
            gap: var(--row-gap);
          }

          & [data-part="row"] {
            display: grid;
            grid-template-columns: minmax(0, 1fr) auto;
            align-items: center;
            gap: var(--noora-spacing-4);
            height: var(--row-height);
          }

          & [data-part="name"] {
            overflow: hidden;
            text-overflow: ellipsis;
            white-space: nowrap;
          }

          & [data-outcome="skip"] [data-part="name"],
          & [data-outcome="miss"] [data-part="name"] {
            color: color-mix(in oklab, var(--noora-surface-label-tertiary) calc(var(--selective-testing-on) * 100%), var(--noora-surface-label-primary));
          }

          & [data-part="outcome"] {
            display: inline-flex;
            opacity: var(--selective-testing-on);
            transform: translateY(calc((1 - var(--selective-testing-on)) * 4px));
          }

          & [data-part="node"] {
            display: flex;
            flex-wrap: wrap;
            align-items: center;
            gap: var(--noora-spacing-2) var(--noora-spacing-3);
            min-height: var(--row-height);
            padding: var(--noora-spacing-2) var(--noora-spacing-4);
            border: 1px solid var(--node-border);
            border-radius: var(--noora-radius-3);
            background: var(--node-background);
            box-sizing: border-box;
          }

          & [data-part="node"][data-lit] {
            border-color: var(--lit-border);
            background: var(--lit-background);
          }

          & [data-part="node"][data-fade] { opacity: calc(1 - var(--selective-testing-on) * 0.5); }

          & [data-part="muted"],
          & [data-part="arrow"] { color: var(--noora-surface-label-tertiary); }

          & [data-part="verdict"] {
            margin-inline-start: auto;
            color: var(--noora-surface-label-tertiary);
            opacity: var(--selective-testing-on);
          }

          & [data-part="verdict"][data-match] {
            color: var(--accent);
            font-weight: var(--noora-font-weight-medium);
          }

          & svg[data-part="graph"] {
            display: block;
            width: 100%;
            max-width: 22rem;
            overflow: visible;

            & rect {
              fill: var(--node-background);
              stroke: var(--node-border);
            }

            & [data-step] rect {
              fill: var(--lit-background);
              stroke: var(--lit-border);
            }

            & line {
              stroke: var(--node-border);
              stroke-width: 1.5px;
            }

            & line[data-step] {
              stroke: var(--lit-border);
              stroke-width: calc(1.5px + var(--selective-testing-on) * 1px);
            }

            & text {
              fill: var(--noora-surface-label-primary);
              font-size: 12px;
              text-anchor: middle;
              dominant-baseline: central;
            }
          }

          & [data-part="row"]:has([data-part="file-list"]) { grid-template-columns: minmax(0, 1fr); }

          & [data-part="file-list"] {
            display: flex;
            gap: var(--noora-spacing-3);
            overflow: hidden;
          }

          & [data-part="file"] {
            padding: var(--noora-spacing-1) var(--noora-spacing-4);
            border: 1px solid var(--node-border);
            border-radius: var(--noora-radius-3);
            background: var(--node-background);
            white-space: nowrap;
          }

          & [data-part="file"][data-lit] {
            border-color: var(--lit-border);
            background: var(--lit-background);
          }

          & [data-part="track"] {
            position: relative;
            height: 0.625rem;
            border-radius: var(--noora-radius-8);
            background: var(--node-background);
          }

          & [data-part="track"][data-bare] { background: transparent; }

          & [data-part="bar"],
          & [data-part="block"] {
            position: absolute;
            inset-block: 0;
            border-radius: var(--noora-radius-8);
            background: var(--accent);
          }

          & [data-part="bar"] {
            inset-inline-start: 0;
            width: calc(var(--value) * var(--selective-testing-on) * 100%);
          }

          & [data-part="block"] {
            inset-inline-start: calc(var(--start) * 100%);
            width: calc(var(--length) * 100% - 2px);
            background: color-mix(in oklab, var(--accent) calc(var(--selective-testing-on) * 100%), var(--noora-surface-label-disabled));
          }

          & [data-outcome="skip"] [data-part="bar"] { background: var(--noora-surface-label-tertiary); }
          & [data-outcome="skip"] [data-part="block"] {
            background: var(--noora-surface-label-disabled);
            opacity: calc(1 - var(--selective-testing-on) * 0.6);
          }

          & [data-part="threshold"] {
            position: absolute;
            inset-block: calc((var(--row-height) - 0.625rem) / -2 - var(--row-gap) / 2);
            inset-inline-start: calc(var(--at) * 100%);
            border-inline-start: 1.5px dashed var(--noora-surface-label-secondary);
          }

        }
      </style>

      <.card icon={@icon} title={@title}>
        <.card_section>
          <div data-part="stage">
            <.scene strategy={@strategy} />
          </div>
        </.card_section>
      </.card>
      <figcaption>{caption(@strategy)}</figcaption>
    </figure>
    """
  end

  defp scene(%{strategy: "rules"} = assigns) do
    assigns =
      assign(assigns, :tests, [
        {"Payments unit tests", "run"},
        {"Payments end-to-end", "run"},
        {"Checkout tests", "skip"},
        {"Search tests", "skip"},
        {"Networking tests", "skip"},
        {"App UI tests", "skip"}
      ])

    ~H"""
    <div>
      <div data-part="label">Rules, checked in order</div>
      <div data-part="rows">
        <div data-part="node">
          <span data-part="muted">If only docs changed</span><span data-part="arrow">→</span><span>skip all tests</span>
          <span data-part="verdict" data-step="1">No match</span>
        </div>
        <div data-part="node" data-lit data-step="2">
          <span data-part="muted">If Payments changed</span><span data-part="arrow">→</span><span>run the Payments tests</span>
          <span data-part="verdict" data-match>Match</span>
        </div>
        <div data-part="node" data-fade data-step="3">
          <span data-part="muted">Otherwise</span><span data-part="arrow">→</span><span>run everything</span>
        </div>
      </div>
    </div>
    <.tests tests={@tests} />
    """
  end

  defp scene(%{strategy: "graph"} = assigns) do
    assigns =
      assign(assigns, :tests, [
        {"Payments tests", "run"},
        {"Checkout tests", "run"},
        {"App UI tests", "run"},
        {"Search tests", "skip"},
        {"Networking tests", "skip"}
      ])

    ~H"""
    <div>
      <div data-part="label">Module graph</div>
      <svg data-part="graph" viewBox="0 0 320 200" role="img" aria-label="Module graph">
        <line x1="160" y1="30" x2="90" y2="100" data-step="2" />
        <line x1="160" y1="30" x2="230" y2="100" />
        <line x1="90" y1="100" x2="60" y2="170" data-step="1" />
        <line x1="90" y1="100" x2="200" y2="170" />
        <line x1="230" y1="100" x2="200" y2="170" />
        <g data-step="2">
          <rect x="115" y="14" width="90" height="32" rx="6" /><text x="160" y="30">App</text>
        </g>
        <g data-step="1">
          <rect x="45" y="84" width="90" height="32" rx="6" /><text x="90" y="100">Checkout</text>
        </g>
        <g>
          <rect x="185" y="84" width="90" height="32" rx="6" /><text x="230" y="100">Search</text>
        </g>
        <g data-step="0">
          <rect x="10" y="154" width="100" height="32" rx="6" /><text x="60" y="170">Payments</text>
        </g>
        <g>
          <rect x="150" y="154" width="100" height="32" rx="6" /><text x="200" y="170">
            Networking
          </text>
        </g>
      </svg>
    </div>
    <.tests tests={@tests} />
    """
  end

  defp scene(%{strategy: "static-analysis"} = assigns) do
    assigns =
      assign(assigns, :tests, [
        {"Price tests", "run"},
        {"Cart tests", "run"},
        {"Search tests", "skip"},
        {"Feed tests", "skip"}
      ])

    ~H"""
    <div>
      <div data-part="label">Import graph</div>
      <svg data-part="graph" viewBox="0 0 330 200" role="img" aria-label="Import graph between files">
        <line x1="45" y1="30" x2="85" y2="170" data-step="1" />
        <line x1="125" y1="30" x2="125" y2="100" data-step="2" />
        <line x1="125" y1="100" x2="85" y2="170" data-step="1" />
        <line x1="205" y1="30" x2="245" y2="170" />
        <line x1="285" y1="30" x2="285" y2="100" />
        <line x1="285" y1="100" x2="245" y2="170" />
        <g data-step="1">
          <rect x="10" y="14" width="70" height="32" rx="6" /><text x="45" y="30">Price test</text>
        </g>
        <g data-step="2">
          <rect x="90" y="14" width="70" height="32" rx="6" /><text x="125" y="30">Cart test</text>
        </g>
        <g>
          <rect x="170" y="14" width="70" height="32" rx="6" /><text x="205" y="30">Search test</text>
        </g>
        <g>
          <rect x="250" y="14" width="70" height="32" rx="6" /><text x="285" y="30">Feed test</text>
        </g>
        <g data-step="1">
          <rect x="90" y="84" width="70" height="32" rx="6" /><text x="125" y="100">Cart</text>
        </g>
        <g>
          <rect x="250" y="84" width="70" height="32" rx="6" /><text x="285" y="100">Feed</text>
        </g>
        <g data-step="0">
          <rect x="50" y="154" width="70" height="32" rx="6" /><text x="85" y="170">Price</text>
        </g>
        <g>
          <rect x="210" y="154" width="70" height="32" rx="6" /><text x="245" y="170">Search</text>
        </g>
      </svg>
    </div>
    <.tests tests={@tests} />
    """
  end

  defp scene(%{strategy: "file-tracing"} = assigns) do
    rows = [
      {"Payments command", ["Payments", "Money", "config.json"], "run"},
      {"Checkout command", ["Checkout", "Payments", "Cart"], "run"},
      {"Search command", ["Search", "Index"], "skip"},
      {"App UI command", ["App", "Payments", "+40 files"], "run"}
    ]

    assigns = assign(assigns, rows: rows, tests: Enum.map(rows, fn {name, _, outcome} -> {name, outcome} end))

    ~H"""
    <.files rows={@rows} label="Files each command read on its last run" />
    <.tests tests={@tests} />
    """
  end

  defp scene(%{strategy: "coverage"} = assigns) do
    rows = [
      {"Charges a card", ["Payments", "Card"], "run"},
      {"Refunds an order", ["Orders", "Payments"], "run"},
      {"Applies a coupon", ["Coupons", "Cart"], "skip"},
      {"Shows the cart", ["Cart"], "skip"},
      {"Searches products", ["Search", "Index"], "skip"},
      {"Loads the feed", ["Feed", "Search"], "skip"}
    ]

    assigns = assign(assigns, rows: rows, tests: Enum.map(rows, fn {name, _, outcome} -> {name, outcome} end))

    ~H"""
    <.files rows={@rows} label="Files each test executed, all in one test command" />
    <.tests tests={@tests} />
    """
  end

  defp scene(%{strategy: "predictive"} = assigns) do
    rows = [
      {"Payments unit tests", 0.82, "run"},
      {"Checkout tests", 0.46, "run"},
      {"Payments end-to-end", 0.31, "run"},
      {"App UI tests", 0.12, "skip"},
      {"Search tests", 0.05, "skip"},
      {"Networking tests", 0.03, "skip"}
    ]

    assigns = assign(assigns, rows: rows, tests: Enum.map(rows, fn {name, _, outcome} -> {name, outcome} end))

    ~H"""
    <div>
      <div data-part="label">Predicted chance of failing</div>
      <div data-part="rows">
        <div
          :for={{_name, value, outcome} <- @rows}
          data-part="row"
          style="grid-template-columns: 1fr"
          data-outcome={outcome}
          data-step="2"
        >
          <div data-part="track">
            <div data-part="bar" style={"--value: #{value}"}></div>
            <div data-part="threshold" style="--at: 0.2"></div>
          </div>
        </div>
      </div>
    </div>
    <.tests tests={@tests} />
    """
  end

  defp scene(%{strategy: "time-budget"} = assigns) do
    tests = [
      {"Payments unit tests", 2, "run"},
      {"Checkout tests", 3, "run"},
      {"Payments end-to-end", 4, "run"},
      {"App UI tests", 6, "skip"},
      {"Networking tests", 2, "skip"},
      {"Search tests", 3, "skip"}
    ]

    total = tests |> Enum.map(&elem(&1, 1)) |> Enum.sum()

    {rows, _} =
      Enum.map_reduce(tests, 0, fn {name, minutes, outcome}, start ->
        {{name, start / total, minutes / total, outcome}, start + minutes}
      end)

    assigns =
      assign(assigns,
        rows: rows,
        budget: 10 / total,
        tests: Enum.map(tests, fn {name, _, outcome} -> {name, outcome} end)
      )

    ~H"""
    <div>
      <div data-part="label">Ranked by risk, 10-minute budget</div>
      <div data-part="rows">
        <div
          :for={{{_name, start, length, outcome}, index} <- Enum.with_index(@rows)}
          data-part="row"
          style="grid-template-columns: 1fr"
          data-outcome={outcome}
          data-step="4"
        >
          <div data-part="track" data-bare>
            <div
              data-part="block"
              data-step={if outcome == "run", do: to_string(index + 1), else: "4"}
              style={"--start: #{start}; --length: #{length}"}
            >
            </div>
            <div data-part="threshold" style={"--at: #{@budget}"}></div>
          </div>
        </div>
      </div>
    </div>
    <.tests tests={@tests} />
    """
  end

  defp tests(assigns) do
    ~H"""
    <div data-part="tests">
      <div data-part="label">What runs</div>
      <div data-part="rows">
        <div :for={{name, outcome} <- @tests} data-part="row" data-step="4" data-outcome={outcome}>
          <span data-part="name">{name}</span>
          <span data-part="outcome"><.outcome outcome={outcome} /></span>
        </div>
      </div>
    </div>
    """
  end

  defp outcome(%{outcome: "run"} = assigns), do: ~H|<.badge label="Run" color="primary" style="fill" />|
  defp outcome(%{outcome: "skip"} = assigns), do: ~H|<.badge label="Skip" color="neutral" style="light-fill" />|

  defp files(assigns) do
    ~H"""
    <div>
      <div data-part="label">{@label}</div>
      <div data-part="rows">
        <div :for={{_name, files, _outcome} <- @rows} data-part="row">
          <div data-part="file-list">
            <span
              :for={file <- files}
              data-part="file"
              data-lit={file == "Payments"}
              data-step={if file == "Payments", do: "1"}
            >
              {file}
            </span>
          </div>
        </div>
      </div>
    </div>
    """
  end

  defp caption("rules"), do: "Someone wrote these rules by hand. The first one that matches the change decides what runs."

  defp caption("graph"),
    do: "Follow the module graph up from the changed module. Every module that depends on it runs its tests."

  defp caption("static-analysis"),
    do: "Follow imports up from the changed file to every test file that loads it, directly or through another file."

  defp caption("file-tracing"),
    do: "Rerun every command that read the changed file. A command that reads a lot reruns on almost any change."

  defp caption("coverage"),
    do: "Run only the tests that executed the changed file on the last full run, even when they all share one command."

  defp caption("predictive"),
    do:
      "A model scores each test's chance of failing from recent edits, graph distance, and past failures, and runs the ones above the line."

  defp caption("time-budget"),
    do: "Rank tests by risk and run them in order until the budget runs out. The rest wait for the full run."
end
