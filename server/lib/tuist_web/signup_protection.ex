defmodule TuistWeb.SignupProtection do
  @moduledoc false
  use Phoenix.Component

  alias Tuist.Authentication.SignupDomains
  alias Tuist.Environment
  alias Tuist.FeatureFlags
  alias TuistWeb.RateLimit.Registration
  alias TuistWeb.SignupCastle
  alias TuistWeb.SignupRadar
  alias TuistWeb.Turnstile

  # The live session already carries the trusted remote IP for password resets.
  def client(session, socket) do
    agent = Phoenix.LiveView.get_connect_info(socket, :user_agent)
    %{ip: session["reset_requester"], user_agent: if(is_binary(agent) and String.valid?(agent), do: agent)}
  end

  defp organization_sso?(oauth), do: oauth["provider"] in ["okta", "oauth2"]

  def provider(oauth) do
    cond do
      organization_sso?(oauth) -> nil
      FeatureFlags.castle_signups_enabled?() -> {:castle, Environment.castle_publishable_key()}
      key = SignupRadar.publishable_key() -> {:radar, key}
      true -> nil
    end
  end

  attr :id, :string, required: true
  attr :provider, :any, required: true

  def field(assigns) do
    ~H"""
    <%= case @provider do %>
      <% {:castle, key} -> %>
        <div id={@id} phx-hook="CastleToken" phx-update="ignore" data-publishable-key={key}>
          <input type="hidden" name="castle-token" />
        </div>
      <% {:radar, key} -> %>
        <SignupRadar.field id={@id} publishable_key={key} />
      <% nil -> %>
    <% end %>
    """
  end

  def verify_signup(assigns, params, action) do
    oauth = Map.get(assigns, :oauth_data)
    email = if oauth, do: oauth["email"], else: get_in(params, ["user", "email"])

    with :ok <- verify(assigns.registration_session_token, params, action),
         :ok <- verify_domain(email, oauth) do
      case provider(oauth) do
        {:castle, _} ->
          SignupCastle.verify(email, params, assigns.signup_client)

        {:radar, _} ->
          client = assigns.signup_client
          {:ok, &SignupRadar.evaluate(&1, params, client)}

        nil ->
          {:ok, fn _ -> :ok end}
      end
    end
  end

  defp verify_domain(email, oauth) do
    if not organization_sso?(oauth) and FeatureFlags.signup_domain_filter_enabled?(),
      do: SignupDomains.verify(email),
      else: :ok
  end

  def verify(session_token, params, expected_action) do
    if Turnstile.required?() do
      with {:allow, _count} <- Registration.hit(session_token),
           :ok <- Turnstile.verify(Map.get(params, "cf-turnstile-response"), expected_action: expected_action) do
        :ok
      else
        {:deny, _limit} -> {:error, :rate_limited}
        {:error, :missing_session} -> {:error, :missing_session}
        {:error, _reason} -> {:error, :turnstile_failed}
      end
    else
      :ok
    end
  end
end
