defmodule LuftServerWeb.Endpoint do
  use Phoenix.Endpoint, otp_app: :luft_server

  socket "/threads/socket", LuftServerWeb.ConversationsSocket,
    auth_token: true,
    websocket: true,
    longpoll: false

  # Only the in-flight sign-in (state, nonce and PKCE verifier) lives in this
  # signed cookie, for the round trip to Tuist. It must be `Lax`: Tuist's
  # redirect back to `/auth/callback` is a cross-site navigation, which
  # carries no `Strict` cookies. The session proper is `LuftServerWeb.Auth`'s
  # opaque cookie, backed by the database.
  @session_options [
    store: :cookie,
    key: "_luft_signin",
    secure: Application.compile_env(:luft_server, :secure_cookies, true),
    signing_salt: "luft-signin",
    encryption_salt: "luft-signin-enc",
    same_site: "Lax",
    http_only: true,
    max_age: 600
  ]

  plug Plug.RequestId
  plug LuftServerWeb.Plugs.ClientContext
  plug Plug.Telemetry, event_prefix: [:phoenix, :endpoint]
  plug LuftServerWeb.Plugs.SecurityHeaders

  plug Plug.Static,
    at: "/brand",
    from: {:luft_server, "priv/static/brand"},
    only:
      ~w(icon.png favicon.png apple-touch-icon.png share.png Caveat.ttf birth-of-venus.webp venus-landscape.webp venus-wind.webp venus-figure.webp venus-shore.webp),
    cache_control_for_etags: "public, max-age=300"

  # The GPUI web edge (`../luft/gpui-web`), which the Dockerfile builds into
  # priv/static/app. Only these files are served; `WebController.app` serves
  # its page, and the rest of the origin stays headless.
  plug Plug.Static,
    at: "/app",
    from: {:luft_server, "priv/static/app"},
    gzip: true,
    only: ~w(main.js luft_gpui_web.js luft_gpui_web_bg.wasm),
    cache_control_for_etags: "public, no-cache"

  plug Plug.Parsers,
    # Plug 1.21 caps JSON at 1MB by default; thread messages carry up to four
    # base64 attachments of 1MiB each (LuftServer.Threads.Attachments).
    parsers: [:urlencoded, {:json, length: 8_000_000}],
    pass: ["application/json", "application/x-www-form-urlencoded"],
    json_decoder: Phoenix.json_library()

  plug Plug.Head
  plug Plug.Session, @session_options
  plug LuftServerWeb.Router
end
