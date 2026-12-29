defmodule Tuist.Sandboxes.DesktopView do
  @moduledoc """
  A macOS sandbox's whole screen, live. simstream's `display` mode
  (`Devices.start_desktop_view/2`) captures the guest's display with
  ScreenCaptureKit, sends it as H.264 over a WebSocket and posts the mouse,
  scroll, key, text and paste messages viewers send back as macOS input
  events. It serves on `@port` of the guest's loopback, which is exposed
  through the sandbox-ports gateway like any sandbox port, for members, so
  the gateway checks the viewer's access to the sandbox (`Ports.authorize/2`)
  when they connect and every 30 seconds after. The stream token is
  simstream's own, a second lock that survives the exposure's token
  rotation. simstream exits five minutes after its last viewer leaves.

  Gated by `FeatureFlags.sandbox_desktop_view_enabled?/1`.
  """
  alias Tuist.Accounts.UserToken
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias Tuist.Repo
  alias Tuist.Sandboxes.Devices
  alias Tuist.Sandboxes.Ports
  alias Tuist.Sandboxes.Sandbox

  # Below the simulator views' 3300-3399, which only simulator hosts use.
  @port 3290

  @doc """
  Opens the sandbox's live view and returns how `viewer` reaches it: a
  program connects a WebSocket to `websocket_url` with `access_token` as the
  `X-Tuist-Port-Token` header and `stream_token` as the subprotocol
  `token.<stream_token>`.
  """
  def view(%Sandbox{} = sandbox, viewer) do
    with {:ok, exposed} <- open(sandbox) do
      url = Ports.url(exposed)

      {:ok,
       %{
         sandbox_id: sandbox.id,
         url: url,
         websocket_url: String.replace_prefix(url, "https://", "wss://"),
         access_token: Ports.access_token(exposed, viewer),
         stream_token: stream_token(sandbox),
         dashboard_url: dashboard_url(sandbox)
       }}
    end
  end

  @doc """
  Opens the sandbox's live view for a dashboard page signed in with
  `session`. The page connects from the Tuist origin to `websocket_url`,
  which carries a grant for the session (`Ports.issue_page_grant/2`), with
  `stream_token` as the subprotocol `token.<stream_token>`.
  """
  def page_view(%Sandbox{} = sandbox, %UserToken{} = session) do
    sandbox = Repo.preload(sandbox, :account)

    # Checked before simstream starts as well as when the grant is issued.
    with :ok <- Ports.authorize(session.user, sandbox),
         :ok <- Ports.session_policy(session, sandbox.account),
         {:ok, exposed} <- open(sandbox),
         {:ok, grant} <- Ports.issue_page_grant(exposed, session) do
      url = String.replace_prefix(Ports.url(exposed), "https://", "wss://")

      {:ok,
       %{
         sandbox_id: sandbox.id,
         websocket_url: url <> "?" <> URI.encode_query(%{"tuist_port_grant" => grant}),
         stream_token: stream_token(sandbox)
       }}
    end
  end

  @doc """
  Whether the sandbox can show its screen live: a member's macOS sandbox of
  an account with the feature. A simulator host's screen shows every
  simulator on it, which each simulator's own view covers.
  """
  def available?(%Sandbox{platform: :darwin, simulator_host: false} = sandbox) do
    sandbox = Repo.preload(sandbox, :account)
    FeatureFlags.sandbox_desktop_view_enabled?(sandbox.account)
  end

  def available?(%Sandbox{}), do: false

  @doc "The sandbox page's Screen tab, which starts showing its screen as it opens."
  def dashboard_url(%Sandbox{} = sandbox) do
    %{account: account} = Repo.preload(sandbox, :account)
    Environment.app_url(path: "/#{account.name}/sandboxes/#{sandbox.id}?tab=screen", route_type: :app)
  end

  defp open(sandbox) do
    if available?(sandbox) do
      # Two opens at once would each start simstream on the port; the second
      # cannot listen and fails the wait.
      started =
        :global.trans({{__MODULE__, sandbox.id}, self()}, fn ->
          Devices.start_desktop_view(sandbox, port: @port, token: stream_token(sandbox))
        end)

      case started do
        :ok -> Ports.expose(sandbox, @port)
        {:error, :view_unavailable} -> {:error, :desktop_view_unavailable}
        {:error, _reason} = error -> error
      end
    else
      {:error, :desktop_view_unsupported}
    end
  end

  # Derived rather than stored, so a reopened view works with the simstream
  # already serving.
  defp stream_token(%Sandbox{id: id}) do
    :hmac
    |> :crypto.mac(:sha256, Environment.secret_key_base(), "tuist sandbox view:" <> id)
    |> Base.url_encode64(padding: false)
  end
end
