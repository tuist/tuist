defmodule TuistWeb.Marketing.Components.Posts.Sandboxes.MacSession do
  @moduledoc """
  A real Claude session with a Mac sidecar. The machine header follows the
  recording's playback position, including when the viewer pauses or seeks.
  """
  use TuistWeb, :live_component
  use Noora

  def render(assigns) do
    ~H"""
    <script :type={Phoenix.LiveView.ColocatedHook} name=".MacSession">
      // Normal-speed cuts (source seconds): 10–13, 24–28, 40–45, 71–78,
      // 109–115, 155–157, 165–173. The timeline follows the edit, not elapsed usage.
      const DURATION = 35;
      const MAC_START = 10;
      const phases = [
        { at: 0, linux: "starting the session", mac: "", state: "not created" },
        { at: 3, linux: "editing HomeView.swift", mac: "", state: "not created" },
        { at: 7, linux: "preparing the Mac sidecar", mac: "", state: "not created" },
        { at: 10, linux: "waiting for the Mac", mac: "starting from the repository prebuild", state: "starting" },
        { at: 12, linux: "syncing the working copy", mac: "receiving the changes", state: "running" },
        { at: 17, linux: "waiting for the build", mac: "building the app", state: "running" },
        { at: 22, linux: "waiting for the simulator", mac: "launching the app in the simulator", state: "running" },
        { at: 25, linux: "receiving the screenshot", mac: "taking a simulator screenshot", state: "running" },
        { at: 29, linux: "showing the result", mac: "screenshot returned", state: "running" },
      ];

      export default {
        mounted() {
          this.video = this.el.querySelector("video");
          this.q = (part) => this.el.querySelector(`[data-part="${part}"]`);
          this.q("lane-mac").style.insetInlineStart = `${100 * MAC_START / DURATION}%`;
          this.sync = () => {
            const time = this.video.currentTime;
            const phase = phases.findLast((phase) => phase.at <= time);
            if (phase !== this.phase) {
              this.phase = phase;
              this.q("linux-doing").textContent = phase.linux;
              this.q("mac-doing").textContent = phase.mac;
              this.q("mac-state").textContent = phase.state;
              this.q("mac").toggleAttribute("data-off", time < MAC_START);
              this.q("mac").toggleAttribute("data-active", time >= MAC_START);
            }
            this.q("lane-linux").style.transform = `scaleX(${time / DURATION})`;
            this.q("lane-mac").style.transform = `scaleX(${Math.max(0, time - MAC_START) / DURATION})`;
          };
          this.tick = () => {
            this.sync();
            this.frame = requestAnimationFrame(this.tick);
          };
          this.onPlay = () => {
            cancelAnimationFrame(this.frame);
            this.tick();
          };
          this.onPause = () => {
            cancelAnimationFrame(this.frame);
            this.sync();
          };
          this.video.addEventListener("play", this.onPlay);
          this.video.addEventListener("pause", this.onPause);
          this.video.addEventListener("ended", this.onPause);
          this.video.addEventListener("timeupdate", this.sync);
          this.video.addEventListener("seeked", this.sync);
          this.sync();

          this.motion = window.matchMedia("(prefers-reduced-motion: reduce)");
          this.onMotionChange = () => { if (this.motion.matches) this.video.pause(); };
          this.motion.addEventListener("change", this.onMotionChange);
          this.observer = new IntersectionObserver((entries) => {
            const visible = entries.some((entry) => entry.isIntersecting);
            if (!visible) this.video.pause();
            else if (!this.started && !this.motion.matches) {
              this.started = true;
              this.video.play().catch(() => {}); // Native controls remain available if autoplay is blocked.
            }
          }, { threshold: 0.4 });
          this.observer.observe(this.video);
        },

        destroyed() {
          cancelAnimationFrame(this.frame);
          this.observer.disconnect();
          this.motion.removeEventListener("change", this.onMotionChange);
          this.video.removeEventListener("play", this.onPlay);
          this.video.removeEventListener("pause", this.onPause);
          this.video.removeEventListener("ended", this.onPause);
          this.video.removeEventListener("timeupdate", this.sync);
          this.video.removeEventListener("seeked", this.sync);
        },
      };
    </script>

    <style :type={TuistWeb.ColocatedCSS}>
      [data-part="mac-session"] {
        --linux: var(--noora-orange-500);
        --mac: var(--noora-blue-500);
        margin: var(--noora-spacing-7) 0;
        color: var(--noora-surface-label-primary);
        font: var(--noora-font-weight-regular) var(--noora-font-body-small);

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
          grid-template-columns: 3em 1fr;
          align-items: center;
          gap: var(--noora-spacing-4);
          color: var(--noora-surface-label-secondary);
        }

        & [data-part="lane"] {
          position: relative;
          height: 10px;
          overflow: hidden;
          border-radius: var(--noora-radius-2);
          background: var(--noora-surface-background-secondary);
        }

        & [data-part="lane-linux"], & [data-part="lane-mac"] {
          position: absolute;
          top: 0;
          bottom: 0;
          width: 100%;
          transform: scaleX(0);
          transform-origin: left;
        }
        & [data-part="lane-linux"], & [data-swatch="linux"] { background: var(--linux); }
        & [data-part="lane-mac"], & [data-swatch="mac"] { background: var(--mac); }

        & video { display: block; width: 100%; height: auto; border-radius: var(--noora-radius-3); }

        @media (max-width: 640px) {
          & [data-part="machines"] { grid-template-columns: 1fr; }
        }
      }

      /* Blog media normally hangs outside the prose; keep this recording inside its card. */
      #marketing-blog-post [data-part="mac-session"] .noora-card .noora-card__section video {
        width: 100%;
        max-width: 100%;
        margin: 0;
      }
    </style>

    <div id={@id} data-part="mac-session" phx-hook=".MacSession" phx-update="ignore">
      <.card icon="device_laptop" title="Claude on Linux, with a Mac sidecar">
        <:actions>
          <.badge label="Idle time removed" color="neutral" style="light-fill" size="small" />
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
              <div data-part="linux-doing">starting the session</div>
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
              <span>Linux</span><div data-part="lane">
                <div data-part="lane-linux"></div>
              </div>
            </div>
            <div data-part="timeline-row">
              <span>Mac</span><div data-part="lane">
                <div data-part="lane-mac"></div>
              </div>
            </div>
          </div>
        </.card_section>
        <.card_section>
          <video
            controls
            muted
            playsinline
            preload="none"
            width="1080"
            height="1320"
            aria-label="Real Claude session: editing the Habits app on Linux, building on a Tuist Mac sidecar, and returning an iPhone simulator screenshot. Normal speed, with idle time removed."
            poster="/marketing/images/blog/2026/12/08/sandboxes-for-every-coding-agent/mac-sidecar-poster.webp"
          >
            <source
              src="/marketing/images/blog/2026/12/08/sandboxes-for-every-coding-agent/mac-sidecar.mp4"
              type="video/mp4"
            />
            <a href="/marketing/images/blog/2026/12/08/sandboxes-for-every-coding-agent/mac-sidecar.mp4">
              Watch the Mac sidecar recording
            </a>
          </video>
        </.card_section>
      </.card>
    </div>
    """
  end
end
