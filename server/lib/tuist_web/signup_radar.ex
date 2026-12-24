defmodule TuistWeb.SignupRadar do
  @moduledoc """
  Scores browser sign-ups with Stripe Radar, to find one person opening many
  accounts for their free compute. The sign-up form carries a hidden field that
  the `RadarSession` hook fills with a Radar session, Stripe's snapshot of the
  device, and `evaluate/3` has it scored once the user exists. Without a session,
  a second field says why and the IP address and user agent are scored instead.

  Scores are only recorded. Nothing here refuses, delays or fails a sign-up.
  Off until the `:signup_evaluations` flag is on.
  """
  use Phoenix.Component

  alias Tuist.Accounts
  alias Tuist.Accounts.User
  alias Tuist.Environment
  alias Tuist.FeatureFlags

  @param "radar-session"
  @error_param "radar-session-error"
  @session_errors ~w(script_failed session_failed timeout)

  @doc """
  The Stripe key the hook needs, or nil when sign-ups are not evaluated.
  """
  def publishable_key do
    if FeatureFlags.signup_evaluations_enabled?(), do: Environment.stripe_publishable_key()
  end

  attr :id, :string, required: true
  attr :publishable_key, :string, required: true

  def field(assigns) do
    assigns = assign(assigns, param: @param, error_param: @error_param)

    ~H"""
    <div
      :if={@publishable_key}
      id={@id}
      phx-hook="RadarSession"
      phx-update="ignore"
      data-publishable-key={@publishable_key}
    >
      <input type="hidden" name={@param} />
      <input type="hidden" name={@error_param} />
    </div>
    """
  end

  @doc """
  The IP address and user agent of the browser, read while the LiveView mounts.
  The address is the one its `live_session` carries for password resets.
  """
  def client(session, socket) do
    %{ip: session["reset_requester"], user_agent: user_agent(socket)}
  end

  # Browsers can send any bytes, and a job's arguments must be valid text.
  defp user_agent(socket) do
    user_agent = Phoenix.LiveView.get_connect_info(socket, :user_agent)
    if is_binary(user_agent) and String.valid?(user_agent), do: user_agent
  end

  def evaluate(%User{} = user, params, client) do
    if FeatureFlags.signup_evaluations_enabled?() do
      Accounts.evaluate_signup(user, evaluated_client(params, client))
    end

    :ok
  end

  # The address and user agent leave the page only when there is no session.
  defp evaluated_client(%{@param => "rse_" <> _ = session}, _client) when byte_size(session) <= 255,
    do: %{radar_session: session}

  defp evaluated_client(params, client),
    do: Map.merge(client, %{radar_session: nil, session_error: session_error(params)})

  defp session_error(%{@error_param => error}) when error in @session_errors, do: error
  defp session_error(_params), do: "missing"
end
