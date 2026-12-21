defmodule TuistWeb.ZeroToBazel.Layouts do
  @moduledoc """
  Zero to Bazel's own HTML document. It shares nothing with the dashboard or
  the marketing site except typography and buttons. The flow loads its own
  stylesheet and particle animation.
  Pages set `head_title`, `head_description`, `canonical_url`, and
  optionally `head_structured_data` and `noindex`.
  """
  use TuistWeb, :html

  import TuistWeb.CSP, only: [get_csp_nonce: 0]

  alias TuistWeb.Marketing.StructuredMarkup

  def root(assigns) do
    ~H"""
    <!DOCTYPE html>
    <html lang="en">
      <head>
        <meta charset="utf-8" />
        <meta name="viewport" content="width=device-width, initial-scale=1" />
        <meta name="csrf-token" content={get_csrf_token()} />
        <title>{@head_title}</title>
        <meta name="description" content={@head_description} />
        <meta :if={assigns[:noindex]} name="robots" content="noindex, nofollow" />
        <link :if={!assigns[:noindex]} rel="canonical" href={@canonical_url} />
        <meta property="og:type" content="website" />
        <meta property="og:site_name" content="Zero to Bazel" />
        <meta property="og:title" content={@head_title} />
        <meta property="og:description" content={@head_description} />
        <meta :if={!assigns[:noindex]} property="og:url" content={@canonical_url} />
        <meta name="twitter:card" content="summary" />
        <link rel="icon" href={~p"/favicon.ico"} />
        <style nonce={get_csp_nonce()}>
          @font-face { font-family: 'Inter Variable'; src: url('/fonts/InterVariable.woff2') format('woff2'); font-weight: 100 900; font-display: swap; }
          @font-face { font-family: 'Geist Mono'; src: url('/fonts/GeistMono-latin.woff2') format('woff2'); font-weight: 100 900; font-display: swap; }
        </style>
        <link
          rel="stylesheet"
          phx-track-static
          href={~p"/zero-to-bazel/assets/bundle.css"}
        />
        <script
          :for={data <- StructuredMarkup.get_json_serialized_structured_data(assigns)}
          nonce={get_csp_nonce()}
          type="application/ld+json"
        >
          <%= raw data %>
        </script>
        <script
          defer
          phx-track-static
          src={~p"/zero-to-bazel/assets/bundle.js"}
        >
        </script>
      </head>
      <body>
        {@inner_content}
      </body>
    </html>
    """
  end

  attr :id, :string, required: true
  attr :step, :string, required: true
  attr :scene, :string, required: true
  slot :inner_block, required: true

  def journey(assigns) do
    ~H"""
    <main id={@id} class="journey" phx-hook="BazelJourney" data-step={@step} data-scene={@scene}>
      <div id={@id <> "-particles"} phx-update="ignore" class="particle-surface" aria-hidden="true">
        <canvas></canvas>
      </div>
      <a class="wordmark" href={~p"/zero-to-bazel"} aria-label="Zero to Bazel home">
        <img src="/marketing/images/brand/tuist-logo-mono-light.svg" width="24" height="24" alt="" />tuist
      </a>
      <button
        type="button"
        class="motion-toggle"
        data-motion-toggle
        aria-label="Pause motion"
        title="Pause motion"
      >
        <svg viewBox="0 0 20 20" width="18" height="18" aria-hidden="true">
          <path class="pause" stroke="currentColor" stroke-width="2.5" d="M7 4v12M13 4v12" />
          <path class="play" fill="currentColor" d="M6 3l11 7-11 7z" />
        </svg>
      </button>
      <div class="journey-panel">{render_slot(@inner_block)}</div>
      <noscript><p class="no-script">
        This guided migration needs JavaScript to sign in and show live progress.
      </p></noscript>
    </main>
    """
  end
end
