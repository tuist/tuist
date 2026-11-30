defmodule TuistWeb.Marketing.Components.Posts.Sandboxes.MacSession do
  @moduledoc """
  A simulated coding agent session for the sandboxes announcement: the agent
  works on a Linux sandbox and creates a Mac to build, test and screenshot the
  app, while a timeline shows how long each machine runs.
  """
  use TuistWeb, :live_component
  use Noora

  @steps [
    %{
      title: "You ask for a streak badge",
      where: nil,
      detail: "Put it on the Today screen, run the tests, and show me on an iPhone."
    },
    %{title: "Edits HomeView.swift", where: :linux, detail: "One line added, right where the agent works."},
    %{
      title: "Creates a Mac",
      where: :mac,
      detail: "create_sandbox boots it from the repository's snapshot, already built."
    },
    %{
      title: "Builds and runs the tests",
      where: :mac,
      detail: "Syncs 2 changed files. 27 tests pass after a 10 s build."
    },
    %{title: "Takes a simulator screenshot", where: :mac, detail: "", image: true},
    %{title: "Reports back", where: :linux, detail: "Done. The Mac pauses on its own once it's idle."}
  ]

  def update(assigns, socket), do: {:ok, socket |> assign(assigns) |> assign(:steps, @steps)}

  def render(assigns) do
    ~H"""
    <script :type={Phoenix.LiveView.ColocatedHook} name=".MacSession">
      const SBX = "sbx_7f3k2m";

      // Each step: sim = simulated seconds it takes; on = which machines are busy.
      const steps = [
        { sim: 5, on: "linux", doing: { linux: "reading your prompt" } },
        { sim: 25, on: "linux", doing: { linux: "editing HomeView.swift" } },
        { sim: 40, on: "linux", mac: "booting", doing: { linux: "waiting for the Mac", mac: "booting the habits-ios snapshot" }, after: { mac: "running" } },
        { sim: 30, on: "both", doing: { linux: "streaming output", mac: "xcodebuild test" } },
        { sim: 22, on: "both", doing: { linux: "waiting", mac: "Simulator: launch app, screenshot" } },
        { sim: 6, on: "linux", doing: { linux: "waiting for you" }, macIdle: true, end: true },
      ];

      const MAC_STATES = { off: "not created", booting: "booting", running: "running", idle: "idle" };

      const fmt = (s) => `${Math.floor(s / 60)}:${String(Math.floor(s % 60)).padStart(2, "0")}`;
      const TOTAL = steps.reduce((sum, step) => sum + step.sim, 0) + 30;

      export default {
        mounted() {
          this.q = (part) => this.el.querySelector(`[data-part="${part}"]`);
          this.rows = [...this.el.querySelectorAll("[data-step]")];
          this.onClick = (event) => {
            if (event.target.closest("[data-action=replay]")) { this.reset(); this.playing = true; this.runStep(); }
          };
          this.el.addEventListener("click", this.onClick);
          this.reset();

          const reduced = window.matchMedia("(prefers-reduced-motion: reduce)").matches;
          this.observer = new IntersectionObserver((entries) => {
            if (!reduced && !this.started && entries.some((entry) => entry.isIntersecting)) {
              this.started = true;
              this.playing = true;
              this.runStep();
            }
          }, { threshold: 0.4 });
          this.observer.observe(this.el);
        },

        destroyed() {
          this.stop();
          this.observer?.disconnect();
          this.el.removeEventListener("click", this.onClick);
        },

        stop() {
          cancelAnimationFrame(this.frame);
          clearTimeout(this.timer);
        },

        reset() {
          this.stop();
          this.rows.forEach((row) => { row.dataset.state = "pending"; });
          this.i = 0; this.clock = 0; this.macT = 0; this.macOn = false;
          this.segs = [{ kind: "linux", start: 0, end: null }];
          this.setMac("off");
          this.q("linux-doing").textContent = "waiting for a prompt";
          this.q("mac-doing").textContent = "";
          this.playing = false;
          this.renderTimeline();
        },

        setMac(state) {
          this.q("mac-state").textContent = MAC_STATES[state];
          this.q("mac").toggleAttribute("data-off", state === "off");
        },

        openSeg(kind) {
          const last = this.segs.filter((seg) => seg.kind.startsWith("mac")).at(-1);
          if (last && last.end == null) { if (last.kind === kind) return; last.end = this.clock; }
          this.segs.push({ kind, start: this.clock, end: null });
        },

        renderTimeline() {
          const draw = (lane, kinds) => {
            lane.innerHTML = this.segs.filter((seg) => kinds.includes(seg.kind)).map((seg) => {
              const end = seg.end ?? this.clock;
              return `<div data-fill="${seg.kind}" style="inset-inline-start:${(seg.start / TOTAL) * 100}%;width:${((end - seg.start) / TOTAL) * 100}%"></div>`;
            }).join("");
          };
          draw(this.q("lane-linux"), ["linux"]);
          draw(this.q("lane-mac"), ["macbusy", "macidle"]);
          this.q("time-linux").textContent = fmt(this.clock);
          this.q("time-mac").textContent = fmt(this.macT);
        },

        runStep() {
          if (this.i >= steps.length) return;
          const s = steps[this.i++];
          this.q("linux").setAttribute("data-active", "");
          this.q("linux-doing").textContent = s.doing?.linux || "";
          if (s.doing?.mac) this.q("mac-doing").textContent = s.doing.mac;
          this.q("mac").toggleAttribute("data-active", s.on === "both" || s.mac === "booting");
          if (s.mac === "booting") { this.macOn = true; this.setMac("booting"); this.openSeg("macbusy"); }
          else if (this.macOn && s.on === "both") { this.setMac("running"); this.openSeg("macbusy"); }
          else if (this.macOn && s.macIdle) { this.setMac("idle"); this.q("mac-doing").textContent = "pauses on its own soon"; this.openSeg("macidle"); }

          const row = this.rows[this.i - 1];
          row.dataset.state = "running";

          const duration = Math.max(500, Math.min(4200, s.sim * 45)) / 1;
          const t0 = performance.now(), c0 = this.clock, m0 = this.macT;
          const tick = () => {
            const k = Math.min(1, (performance.now() - t0) / duration);
            this.clock = c0 + s.sim * k;
            if (this.macOn) this.macT = m0 + s.sim * k;
            this.renderTimeline();
            if (k < 1) { this.frame = requestAnimationFrame(tick); return; }
            row.dataset.state = "done";
            if (s.after?.mac) this.setMac(s.after.mac);
            if (s.end) {
              this.q("mac").removeAttribute("data-active");
              this.playing = false;
              return;
            }
            if (this.playing) this.timer = setTimeout(() => this.runStep(), 650);
          };
          tick();
        },
      };
    </script>

    <style :type={TuistWeb.ColocatedCSS}>
      [data-part="mac-session"] {
        --linux: var(--noora-orange-500);
        --mac: var(--noora-blue-500);
        --mac-idle: var(--noora-alpha-blue-24);
        margin: var(--noora-spacing-7) 0;
        color: var(--noora-surface-label-primary);
        font: var(--noora-font-weight-regular) var(--noora-font-body-small);

        & [data-part="controls"] {
          display: flex;
          flex-wrap: wrap;
          gap: var(--noora-spacing-3);
        }

        & [data-part="machines"] {
          display: grid;
          grid-template-columns: 1fr 1fr;
          gap: var(--noora-spacing-4);
        }

        & [data-part="linux"], & [data-part="mac"] {
          min-width: 0;
          padding: var(--noora-spacing-5);
          border: 1px solid var(--marketing-stroke-default);
          border-radius: var(--noora-radius-4);
          background: var(--noora-surface-background-primary);
          transition: border-color 0.3s, opacity 0.3s;
        }

        & [data-part="linux"][data-active] { border-color: var(--linux); }
        & [data-part="mac"][data-active] { border-color: var(--mac); }
        & [data-part="mac"][data-off] { opacity: 0.6; }

        & [data-part="machine-header"] {
          display: flex;
          align-items: center;
          justify-content: space-between;
          gap: var(--noora-spacing-3);
          font-weight: var(--noora-font-weight-medium);
        }

        & [data-part="machine-name"] {
          display: inline-flex;
          align-items: center;
          gap: var(--noora-spacing-2);
        }

        & [data-part="swatch"] {
          width: 8px;
          height: 8px;
          border-radius: var(--noora-radius-99);
        }

        & [data-part="linux-doing"], & [data-part="mac-doing"] {
          min-height: 1.5em;
          margin-top: var(--noora-spacing-3);
          overflow: hidden;
          color: var(--noora-surface-label-secondary);
          font: var(--noora-font-weight-regular) var(--noora-font-code-small);
          text-overflow: ellipsis;
          white-space: nowrap;
        }

        & [data-part="machine-state"], & [data-part="mac-state"] {
          color: var(--noora-surface-label-tertiary);
          font-weight: var(--noora-font-weight-regular);
        }

        & [data-part="meter"] {
          display: grid;
          gap: var(--noora-spacing-3);
          margin-top: var(--noora-spacing-5);
        }

        & [data-part="timeline-row"] {
          display: grid;
          grid-template-columns: 3em 1fr 3em;
          align-items: center;
          gap: var(--noora-spacing-4);
          color: var(--noora-surface-label-secondary);

          & b {
            color: var(--noora-surface-label-primary);
            font-weight: var(--noora-font-weight-medium);
            font-variant-numeric: tabular-nums;
            text-align: end;
          }
        }

        & [data-part^="lane-"] {
          position: relative;
          height: 10px;
          overflow: hidden;
          border-radius: var(--noora-radius-2);
          background: var(--noora-surface-background-secondary);
        }

        & [data-fill] { position: absolute; top: 0; bottom: 0; }
        & [data-fill="linux"], & [data-swatch="linux"] { background: var(--linux); }
        & [data-fill="macbusy"], & [data-swatch="mac"] { background: var(--mac); }
        & [data-fill="macidle"], & [data-swatch="mac-idle"] { background: var(--mac-idle); }

        & [data-part="steps"] {
          display: grid;
          margin: 0;
          padding: 0;
          list-style: none;
        }

        & [data-step] {
          position: relative;
          display: grid;
          grid-template-columns: 20px 1fr auto;
          gap: var(--noora-spacing-2) var(--noora-spacing-4);
          padding-bottom: var(--noora-spacing-6);
        }

        & [data-step]:last-child { padding-bottom: 0; }

        /* The blog's prose styles space list items; the step grid sets its own. */
        & [data-step] { margin: 0; padding-inline-start: 0; align-items: center; }
        & [data-step] > * { margin: 0; }

        /* The line joining each step's icon to the next. */
        & [data-step]:not(:last-child)::before {
          position: absolute;
          top: 24px;
          bottom: 2px;
          inset-inline-start: 9.5px;
          width: 1px;
          background: var(--marketing-stroke-default);
          content: "";
        }

        & [data-part="step-icon"] {
          display: flex;
          align-items: center;
          justify-content: center;
          height: 20px;

          & > * { display: none; }
        }

        & [data-state="pending"] [data-part="pending"],
        & [data-state="running"] [data-part="running"],
        & [data-state="done"] [data-part="done"] { display: inline-flex; }

        & [data-part="pending"] {
          width: 8px;
          height: 8px;
          border: 1px solid var(--noora-surface-label-tertiary);
          border-radius: var(--noora-radius-99);
        }

        & [data-part="running"] { color: var(--noora-surface-label-secondary); }
        & [data-part="done"] { color: var(--noora-surface-label-success); }

        & [data-part="step-title"] {
          font: var(--noora-font-weight-medium) var(--noora-font-body-medium);
          transition: color 0.3s;
        }

        & [data-state="pending"] [data-part="step-title"] { color: var(--noora-surface-label-tertiary); }

        & [data-part="step-detail"] {
          grid-column: 2 / -1;
          line-height: 20px;
          color: var(--noora-surface-label-secondary);
        }

        & [data-state="pending"] [data-part="step-detail"] { display: none; }
        & [data-state="done"] [data-part="step-detail"] { animation: mac-session-enter 0.3s ease both; }

        & [data-part="step-image"] {
          display: flex;
          align-items: flex-end;
          gap: var(--noora-spacing-4);
          margin-top: var(--noora-spacing-3);
        }

        & [data-part="caption"] { color: var(--noora-surface-label-tertiary); }

        & code {
          padding: 0 var(--noora-spacing-1);
          border-radius: var(--noora-radius-1);
          background: var(--noora-surface-background-secondary);
          font: var(--noora-font-weight-regular) var(--noora-font-code-small);
        }

        @media (max-width: 640px) {
          & [data-part="machines"] { grid-template-columns: 1fr; }
        }
      }

      /* The blog hangs every post image to 780px; the framed screenshot keeps its own size. */
      #marketing-blog-post [data-part="mac-session"] [data-part="step-image"] img[data-part="screenshot"] {
        flex: none;
        margin: 0;
        border: 0;
        border-radius: 0;
        box-shadow: none;
        background: none;
        padding: 0;
        width: 150px;
        max-width: 150px;
        height: auto;
      }

      @keyframes mac-session-enter {
        from { opacity: 0; transform: translateY(4px); }
        to { opacity: 1; transform: none; }
      }

      @media (prefers-reduced-motion: reduce) {
        [data-part="mac-session"] [data-part="step-detail"] { animation: none; }
      }
    </style>

    <div id={@id} data-part="mac-session" phx-hook=".MacSession" phx-update="ignore">
      <.card icon="device_laptop" title="A simulated agent session">
        <:actions>
          <.button type="button" size="small" variant="secondary" label="Replay" data-action="replay" />
        </:actions>
        <.card_section>
          <div data-part="machines">
            <div data-part="linux" data-active>
              <div data-part="machine-header">
                <span data-part="machine-name">
                  <span data-part="swatch" data-swatch="linux"></span> Linux sandbox
                </span>
                <span data-part="machine-state">running</span>
              </div>
              <div data-part="linux-doing"></div>
            </div>
            <div data-part="mac" data-off>
              <div data-part="machine-header">
                <span data-part="machine-name">
                  <span data-part="swatch" data-swatch="mac"></span> macOS sandbox
                </span>
                <span data-part="mac-state">not created</span>
              </div>
              <div data-part="mac-doing"></div>
            </div>
          </div>

          <div data-part="meter" aria-hidden="true">
            <div data-part="timeline-row">
              <span>Linux</span><div data-part="lane-linux"></div><b data-part="time-linux">0:00</b>
            </div>
            <div data-part="timeline-row">
              <span>Mac</span><div data-part="lane-mac"></div><b data-part="time-mac">0:00</b>
            </div>
          </div>
        </.card_section>
        <.card_section>
          <ol data-part="steps">
            <li :for={step <- @steps} data-step data-state="pending">
              <span data-part="step-icon" aria-hidden="true">
                <span data-part="pending"></span>
                <span data-part="running"><.spinner size="medium" /></span>
                <span data-part="done"><.circle_check /></span>
              </span>
              <span data-part="step-title">{step.title}</span>
              <span>
                <.badge
                  :if={step.where == :linux}
                  label="Linux"
                  color="warning"
                  style="light-fill"
                  size="small"
                />
                <.badge
                  :if={step.where == :mac}
                  label="Mac"
                  color="information"
                  style="light-fill"
                  size="small"
                />
              </span>
              <div data-part="step-detail">
                {step.detail}
                <div :if={step[:image]} data-part="step-image">
                  <img
                    data-part="screenshot"
                    src="/marketing/images/blog/2026/12/01/sandboxes-for-every-coding-agent/simulator-screenshot.png"
                    alt="The habits app on an iPhone 17 Pro simulator, showing a 12-day streak badge above the Today title"
                    width="480"
                    height="997"
                    loading="lazy"
                  />
                  <span data-part="caption">home.png, from the Mac's simulator</span>
                </div>
              </div>
            </li>
          </ol>
        </.card_section>
      </.card>
    </div>
    """
  end
end
