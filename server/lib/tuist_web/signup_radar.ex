defmodule TuistWeb.SignupRadar do
  @moduledoc """
  Scores browser sign-ups with Stripe Radar, to find one person opening many
  accounts for their free compute. The sign-up form carries a hidden field that
  the `RadarSession` hook fills with a Radar session, Stripe's snapshot of the
  device, and `evaluate/2` has it scored once the user exists.

  Scores are only recorded. Nothing here refuses, delays or fails a sign-up.
  Off until the `:signup_evaluations` flag is on.
  """
  use Phoenix.Component

  alias Tuist.Accounts
  alias Tuist.Accounts.User
  alias Tuist.Environment
  alias Tuist.FeatureFlags

  @param "radar-session"

  @doc """
  The Stripe key the hook needs, or nil when sign-ups are not evaluated.
  """
  def publishable_key do
    if FeatureFlags.signup_evaluations_enabled?(), do: Environment.stripe_publishable_key()
  end

  attr :id, :string, required: true
  attr :publishable_key, :string, required: true

  def field(assigns) do
    assigns = assign(assigns, :param, @param)

    ~H"""
    <div
      :if={@publishable_key}
      id={@id}
      phx-hook="RadarSession"
      phx-update="ignore"
      data-publishable-key={@publishable_key}
    >
      <input type="hidden" name={@param} />
    </div>
    """
  end

  def evaluate(%User{} = user, params) do
    if FeatureFlags.signup_evaluations_enabled?() do
      Accounts.evaluate_signup(user, radar_session(params))
    end

    :ok
  end

  defp radar_session(%{@param => "rse_" <> _ = session}) when byte_size(session) <= 255, do: session
  defp radar_session(_params), do: nil
end
