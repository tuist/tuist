defmodule TuistWeb.Marketing.MarketingIllustrations do
  @moduledoc """
  Inline marketing illustrations (Figma exports, 400x152 wireframes).

  The SVG sources live in `assets/marketing/illustrations/` and are read at
  compile time; their hardcoded greys are rewritten to the marketing
  illustration ramp tokens, so the artwork follows the design tokens (and a
  future dark mode) and its parts can be targeted with CSS for hover
  interactions.
  """
  use Phoenix.Component
  use TuistWeb, :verified_routes

  import Phoenix.HTML, only: [raw: 1]

  @illustrations_path Path.expand("../../../../assets/marketing/illustrations", __DIR__)

  # Greys used by the Figma exports -> illustration ramp tokens; window fills
  # and the open-source purple get explicit light/dark pairs.
  @color_tokens %{
    "#E6E8EA" => "var(--marketing-illustration-neutral-2)",
    "#D9DBDD" => "var(--marketing-illustration-neutral-3)",
    "#C9CCCF" => "var(--marketing-illustration-neutral-4)",
    "#EFF0F1" => "var(--marketing-illustration-neutral-1)",
    "#F7F7F7" => "light-dark(var(--noora-neutral-light-100), var(--noora-neutral-dark-1100))",
    "#FDFDFD" => "var(--noora-surface-background-primary)",
    "#6F2CFF" => "light-dark(var(--noora-purple-500), var(--noora-purple-400))",
    "#8366FF" => "light-dark(var(--noora-purple-400), var(--noora-purple-300))"
  }

  # Shield SOC badge (security card): grey outline on the neutral ramp,
  # lettering on purple-400 — the same purple as the OSS logo stroke and
  # the infra cards' highlighted face borders. The hover dither is a
  # DitherTexture canvas clipped to the shield (see marketing_html/home.html.heex),
  # not a recolored SVG twin.
  @security_badge_tokens %{
    "#C9CCCF" => "var(--marketing-illustration-neutral-4)",
    "#8B8E91" => "var(--noora-purple-400)"
  }

  # Tuist Runners chip drawings (pricing page): they sit quietly behind the
  # price card, so every grey lands a few neutral steps from the surface.
  # The board is the tertiary surface, and the lettering gradient
  # (LETTERING_* stops) is shared so "M5" and "x86" match.
  @runner_tokens %{
    "#EFF0F1" => "var(--noora-surface-background-tertiary)",
    "#FDFDFD" => "light-dark(var(--noora-neutral-light-50), var(--noora-neutral-dark-1100))",
    "LETTERING_STROKE_TOP" => "light-dark(var(--noora-neutral-light-800), var(--noora-neutral-dark-400))",
    "LETTERING_STROKE_BOTTOM" => "light-dark(var(--noora-neutral-light-500), var(--noora-neutral-dark-700))",
    "LETTERING_FILL_TOP" => "light-dark(var(--noora-neutral-light-200), var(--noora-neutral-dark-1000))",
    "LETTERING_FILL_BOTTOM" => "light-dark(var(--noora-neutral-light-50), var(--noora-neutral-dark-1100))"
  }

  # Each drawing uses its own greys for the same roles: component fills,
  # outlines, and the dashed guides.
  @runners_macos_tokens Map.merge(@runner_tokens, %{
                          "#E6E8EA" => "light-dark(var(--noora-neutral-light-200), var(--noora-neutral-dark-900))",
                          "#535659" => "light-dark(var(--noora-neutral-light-500), var(--noora-neutral-dark-800))",
                          "#707478" => "light-dark(var(--noora-neutral-light-400), var(--noora-neutral-dark-700))"
                        })

  @runners_linux_tokens Map.merge(@runner_tokens, %{
                          "#C9CCCF" => "light-dark(var(--noora-neutral-light-400), var(--noora-neutral-dark-900))",
                          "#A2A5A8" => "light-dark(var(--noora-neutral-light-500), var(--noora-neutral-dark-800))",
                          "#8B8E91" => "light-dark(var(--noora-neutral-light-500), var(--noora-neutral-dark-700))"
                        })

  # Isometric railway junction (switch page hero): #1… is the straight white
  # Gradle track, #2… the purple Tuist track that leaves it. Each lists the
  # top, side and outline of the ties, then of the rails.
  @switch_tracks_tokens %{
    "#100001" => "var(--noora-surface-background-primary)",
    "#100002" => "var(--marketing-illustration-neutral-1)",
    "#100003" => "var(--marketing-illustration-neutral-2)",
    "#100004" => "light-dark(var(--noora-neutral-light-50), var(--noora-neutral-dark-300))",
    "#100005" => "light-dark(var(--noora-neutral-light-300), var(--noora-neutral-dark-800))",
    "#100006" => "light-dark(var(--noora-neutral-light-600), var(--noora-neutral-dark-600))",
    "#200001" => "var(--noora-surface-background-primary)",
    "#200002" => "light-dark(var(--noora-purple-50), var(--noora-purple-900))",
    "#200003" => "light-dark(var(--noora-purple-200), var(--noora-purple-800))",
    "#200004" => "light-dark(var(--noora-purple-300), var(--noora-purple-500))",
    "#200005" => "light-dark(var(--noora-purple-400), var(--noora-purple-800))",
    "#200006" => "light-dark(var(--noora-purple-400), var(--noora-purple-600))"
  }

  # {rendered name, source file, color map}
  @svg_specs Enum.map(
               ~w(previews-iphone transparency-windows transparency-open-source transparency-stacked-faces transparency-stacked-faces-wide),
               &{&1, &1, @color_tokens}
             ) ++
               [
                 {"security-soc-badge", "security-soc-badge", @security_badge_tokens},
                 {"runners-macos", "runners-macos", @runners_macos_tokens},
                 {"runners-linux", "runners-linux", @runners_linux_tokens},
                 {"switch-tracks", "switch-tracks", @switch_tracks_tokens}
               ]

  @svgs Map.new(@svg_specs, fn {name, file, tokens} ->
          path = Path.join(@illustrations_path, "#{file}.svg")
          Module.put_attribute(__MODULE__, :external_resource, path)

          svg =
            Enum.reduce(tokens, File.read!(path), fn {hex, token}, acc ->
              String.replace(acc, hex, token)
            end)

          {name, svg}
        end)

  # Share the footer artwork across navigations while inheriting the page's theme.
  def soc_badge(assigns) do
    ~H"""
    <svg width="152" height="152" viewBox="0 0 152 152" fill="none">
      <use href={~p"/marketing/images/soc-badge.svg" <> "#badge"} />
    </svg>
    """
  end

  attr :name, :string, required: true, values: Map.keys(@svgs)

  def illustration(assigns) do
    assigns = assign(assigns, :svg, Map.fetch!(@svgs, assigns.name))

    ~H"""
    {raw(@svg)}
    """
  end

  # The cache page's card illustrations, shared with the Gradle switch page.
  # Their styles are in css/routes/cache.css.

  # Seven build columns: a ghost bar for the uncached build with the cached
  # time as a purple box at its foot. Box heights are proportional
  # (205 * cached / cold).
  @minimal_overhead_columns [
    %{label: "CI", cold: "06m50s", cached: "84s", box_height: 42},
    %{label: "CI", cold: "05m39s", cached: "91s", box_height: 55},
    %{label: "LOCAL", cold: "16m14s", cached: "95s", box_height: 20},
    %{label: "CI", cold: "05m56s", cached: "99s", box_height: 57},
    %{label: "CI", cold: "08m12s", cached: "72s", box_height: 30},
    %{label: "CI", cold: "11m40s", cached: "82s", box_height: 24},
    %{label: "LOCAL", cold: "04m50s", cached: "92s", box_height: 65}
  ]

  @doc """
  Uncached build times collapsing into their cached times.
  """

  def cache_minimal_overhead(assigns) do
    assigns = assign(assigns, :columns, @minimal_overhead_columns)

    ~H"""
    <figure
      data-part="illustration"
      data-illustration="minimal-overhead"
      aria-hidden="true"
      id="cache-minimal-overhead"
      phx-hook="CacheMinimalOverhead"
      phx-update="ignore"
    >
      <%!-- Columns are 50px wide, 30px apart (Figma). Each ghost bar
      is filled by a DitherTexture canvas — the dividers' Bayer grain,
      but with a gentler density ramp so the fill stays subtle —
      phase-shifted per column. The CacheMinimalOverhead hook plays
      the scroll-triggered collapse entrance: solid cost bars squash
      down into the cached boxes, leaving the ghosts behind. --%>
      <div
        :for={{column, index} <- Enum.with_index(@columns)}
        data-part="column"
        style={"--delay: #{index * 120}ms; --box-height: #{column.box_height}px;"}
      >
        <span data-part="label">{column.label}</span>
        <div data-part="ghost" style={"height: #{203 - column.box_height}px;"}>
          <canvas
            data-part="dither"
            id={"cache-minimal-overhead-dither-#{index}"}
            phx-hook="DitherTexture"
            phx-update="ignore"
            data-pitch="2"
            data-dot="2"
            data-top="0.1"
            data-bottom="0.35"
            data-wave="0.25"
            data-wave-scale="2.5"
            data-levels="0"
            data-speed="1"
            data-phase={index * 7}
            data-dither="on"
            data-opacity="0.25"
          ></canvas>
          <span data-part="value">{column.cold}</span>
        </div>
        <div data-part="cached" style={"height: #{column.box_height}px;"}>
          <span data-part="value">{column.cached}</span>
        </div>
        <span data-part="collapse"></span>
      </div>
    </figure>
    """
  end

  @doc """
  The spinning dotted globe with cache region markers.
  """
  attr :csp_nonce, :string, required: true

  def cache_globe(assigns) do
    ~H"""
    <%!-- Dotted globe: a slowly spinning sphere of small squares
    rendered by the DitherGlobe hook — land as a dense dot field, a
    sparse ocean grain, faint specks lifting off the land — on the
    marketing illustration ramp, with pulsing purple region markers.
    The look is tuned entirely through the data attributes below. --%>
    <figure data-part="illustration" data-illustration="low-latency" aria-hidden="true">
      <canvas
        id="cache-low-latency-globe"
        phx-hook="DitherGlobe"
        phx-update="ignore"
        data-size="2.05"
        data-tilt-x="0.07"
        data-tilt-z="-0.26"
        data-speed="0.15"
        data-meridians="0"
        data-parallels="0"
        data-density="90"
        data-shade="0"
        data-land="90"
        data-ocean="30"
        data-limb="0"
        data-points="50000"
        data-dot-size="1"
        data-emit="30"
        data-emit-speed="40"
        data-emit-life="4.5"
        data-emit-opacity="40"
        data-offset-x="0"
        data-offset-y="136"
      ></canvas>
      <span data-part="fade"></span>
      <%!-- Instant first paint: a tiny inline dot-sphere drawn while
      the HTML streams in, so the card never sits empty waiting for
      the marketing bundle on slow connections. The DitherGlobe hook
      repaints the full globe over it as soon as it mounts. (HEEx
      does not interpolate braces inside script tags.) The CSP nonce
      is required — without it the browser blocks the inline script
      and the card sits empty until the hook mounts. --%>
      <script nonce={@csp_nonce}>
        (() => {
          var c = document.getElementById("cache-low-latency-globe");
          if (!c || c.getAttribute("width")) return;
          var host = c.parentElement;
          var r = host.getBoundingClientRect();
          var w = Math.round(r.width);
          var h = Math.round(r.height);
          if (!w || !h) return;
          var dpr = Math.min(devicePixelRatio || 1, 2);
          c.width = w * dpr;
          c.height = h * dpr;
          var x = c.getContext("2d");
          x.setTransform(dpr, 0, 0, dpr, 0, 0);
          var d = c.dataset;
          var rad = (Math.min(w, h) / 2) * (+d.size || 1);
          var cx = w / 2 + (+d.offsetX || 0);
          var cy = h / 2 + (+d.offsetY || 0);
          var probe = document.createElement("span");
          probe.style.color = "var(--marketing-cache-globe-dither-mid)";
          host.appendChild(probe);
          x.fillStyle = getComputedStyle(probe).color;
          probe.remove();
          var ga = Math.PI * (3 - Math.sqrt(5));
          var seed = 7;
          for (var i = 0; i < 6000; i++) {
            var y = 1 - ((i + 0.5) * 2) / 6000;
            var rr = Math.sqrt(1 - y * y);
            var t = ga * i;
            var px = Math.cos(t) * rr;
            var pz = Math.sin(t) * rr;
            if (pz < 0.05) continue;
            seed = (seed * 1103515245 + 12345) & 2147483647;
            if (seed / 2147483647 > 0.4) continue;
            var gx = Math.round((cx + px * rad) / 2) * 2;
            var gy = Math.round((cy - y * rad) / 2) * 2;
            x.fillRect(gx, gy, 2, 2);
          }
        })();
      </script>
    </figure>
    """
  end

  @observability_labels %{
    "xcode" => %{heading: "Cacheable targets", saved: "Compilation time saved", pulls: "Binary cache pulls"},
    "gradle" => %{heading: "Cacheable tasks", saved: "Build time saved", pulls: "Cache downloads"}
  }

  @doc """
  The cache dashboard, in the vocabulary of one build system.
  """
  attr :build_system, :string, default: "xcode", values: Map.keys(@observability_labels)

  def cache_observability(assigns) do
    assigns = assign(assigns, :labels, Map.fetch!(@observability_labels, assigns.build_system))

    ~H"""
    <%!-- Observability dashboard: static HTML rebuild of the Figma
    comp — a cacheable-targets panel with a segmented distribution
    bar and legend, three stat cards, and a blurred gradient fade at
    the bottom edge. Decorative (aria-hidden), so the labels stay
    untranslated like the other cards' chart annotations. --%>
    <figure
      data-part="illustration"
      data-illustration="observability"
      aria-hidden="true"
      id="cache-observability"
      phx-hook="CacheObservability"
      phx-update="ignore"
    >
      <div data-part="dashboard">
        <div data-part="panel">
          <p data-part="heading">
            {@labels.heading}: <strong>127</strong>
          </p>
          <div data-part="bar">
            <span data-part="segment" data-segment="local"></span>
            <span data-part="segment" data-segment="remote"></span>
            <span data-part="segment" data-segment="uploaded"></span>
          </div>
          <ul data-part="legend">
            <li data-segment="local">Local</li>
            <li data-segment="remote">Remote</li>
            <li data-segment="uploaded">Uploaded</li>
          </ul>
        </div>
        <div data-part="stats">
          <div data-part="stat">
            <span data-part="label">Cache hit rate</span>
            <span data-part="value">78%</span>
          </div>
          <div data-part="stat">
            <span data-part="label">{@labels.saved}</span>
            <span data-part="value">15m</span>
          </div>
          <div data-part="stat">
            <span data-part="label">{@labels.pulls}</span>
            <span data-part="value">200 MB</span>
          </div>
        </div>
      </div>
      <span data-part="fade"></span>
    </figure>
    """
  end

  @build_systems [
    {"xcode", "XCODE", "APPLE\u00A0ECOSYSTEM"},
    {"bazel", "BAZEL", "GOOGLE\u00A0OPEN\u00A0SOURCE"},
    {"gradle", "GRADLE", "GRADLE\u00A0PROJECT"}
  ]

  @doc """
  The deck of build system panels, with one system in front.
  """
  attr :front, :string, default: "xcode", values: Enum.map(@build_systems, &elem(&1, 0))

  def cache_build_decks(assigns) do
    {front, rest} = Enum.split_with(@build_systems, &(elem(&1, 0) == assigns.front))
    assigns = assign(assigns, :systems, front ++ rest)

    ~H"""
    <%!-- Build-system blueprint card (Figma: 382x182): the system and
    its ecosystem in the header, a faint drafting grid below, and
    Apple's app-icon grid system — rounded square, concentric
    circles, diagonals, center axes — drawn over it as an inline
    SVG. Decorative (aria-hidden), labels untranslated like the
    other cards' chart annotations. --%>
    <figure
      data-part="illustration"
      data-illustration="build-systems"
      aria-hidden="true"
      id="cache-build-decks"
      phx-hook="CacheBuildDecks"
      phx-update="ignore"
    >
      <%!-- One blueprint panel per build system, stacked like a
      deck: Xcode in front, Bazel and Gradle behind it, each peeking
      only its header row and drawn slightly narrower the deeper it
      sits. Each system carries its own drafting pattern — a square
      grid for Xcode, a diamond lattice for Bazel, an arc-stencil
      tessellation for Gradle. --%>
      <div
        :for={{{system, name, ecosystem}, index} <- Enum.with_index(@systems)}
        data-part="panel"
        data-system={system}
        data-pos={index}
      >
        <header data-part="header">
          <span data-part="system">{name}</span>
          <span data-part="platform">{ecosystem}</span>
        </header>
        <div data-part="grid"></div>
      </div>
      <span data-part="fade"></span>
    </figure>
    """
  end
end
