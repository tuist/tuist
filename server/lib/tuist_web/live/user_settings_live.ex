defmodule TuistWeb.UserSettingsLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import Phoenix.Component

  alias Ecto.Changeset
  alias Tuist.Accounts
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserPasskey
  alias Tuist.Accounts.UserSSHKey
  alias Tuist.Environment
  alias Tuist.Locale, as: SharedLocale

  @impl true
  def mount(params, _session, %{assigns: %{current_user: current_user}} = socket) do
    ssh_host = Environment.sandbox_ssh_host()

    sections = [
      %{id: "general", label: dgettext("dashboard", "General"), icon: "settings", path: ~p"/users/settings"},
      %{
        id: "security",
        label: dgettext("dashboard", "Security"),
        icon: "lock",
        path: ~p"/users/settings?section=security"
      },
      %{
        id: "ssh-keys",
        label: dgettext("dashboard_account", "SSH keys"),
        icon: "devices_code",
        path: ~p"/users/settings?section=ssh-keys"
      }
    ]

    sections = Enum.reject(sections, &(&1.id == "ssh-keys" and is_nil(ssh_host)))
    section = Enum.find(sections, hd(sections), &(&1.id == params["section"]))

    {:ok,
     socket
     |> TuistWeb.LayoutLive.assign_latest_app_release()
     |> assign(sections: sections, section: section)
     |> assign(:head_title, "#{section.label} · #{dgettext("dashboard_account", "Personal settings")} · Tuist")
     |> assign(flash_message: nil, delete_user_form: to_form(%{"email" => ""}, id: "delete-user"))
     |> assign(preferred_locale_form: to_form(%{"preferred_locale" => current_user.preferred_locale || "browser"}))
     |> assign(passkeys_enabled?: TuistWeb.UserPasskeyController.enabled?(), mfa_secret: nil)
     |> assign(:fresh_session?, UserMFA.fresh_session?(socket.assigns.current_user_session, current_user))
     |> assign(:mfa_enabled?, UserMFA.enabled?(current_user))
     |> assign(:passkeys, if(section.id == "security", do: UserPasskey.list(current_user), else: []))
     |> assign(:ssh_keys, if(section.id == "ssh-keys", do: UserSSHKey.list(current_user), else: []))
     |> assign(:ssh_key_form, to_form(%{"name" => "", "public_key" => ""}, as: :ssh_key))
     |> assign(:ssh_host, ssh_host), layout: false}
  end

  @impl true
  def handle_event("setup_authenticator", _params, socket) do
    case UserMFA.begin_enrollment(socket.assigns.current_user, socket.assigns.current_user_session) do
      {:ok, factor} -> {:noreply, assign(socket, mfa_secret: factor.secret, fresh_session?: true)}
      {:error, :already_enabled} -> {:noreply, assign(socket, mfa_secret: nil, mfa_enabled?: true)}
      {:error, _} -> {:noreply, assign(socket, mfa_secret: nil, fresh_session?: false)}
    end
  end

  def handle_event("authenticator_modal_change", %{"open" => false}, socket) do
    :ok = UserMFA.cancel_enrollment(socket.assigns.current_user, socket.assigns.current_user_session)
    {:noreply, assign(socket, :mfa_secret, nil)}
  end

  def handle_event("authenticator_modal_change", _params, socket), do: {:noreply, socket}

  def handle_event("close_authenticator_modal", _params, socket) do
    {:noreply, push_event(socket, "close-modal", %{id: "setup-authenticator-modal"})}
  end

  def handle_event("close-security-modal", %{"id" => id}, socket) do
    {:noreply, push_event(socket, "close-modal", %{id: id})}
  end

  def handle_event("open-security-modal", %{"id" => id}, socket) do
    {:noreply, push_event(socket, "open-modal", %{id: id})}
  end

  def handle_event("add_ssh_key", %{"ssh_key" => params}, socket) do
    %{current_user: user, current_user_session: session} = socket.assigns

    case UserSSHKey.add(user, session, params["public_key"] || "", params["name"]) do
      {:ok, _key} ->
        {:noreply,
         socket
         |> assign(
           ssh_keys: UserSSHKey.list(user),
           flash_message: {"success", dgettext("dashboard_auth", "SSH key added.")}
         )
         |> assign(:ssh_key_form, to_form(%{"name" => "", "public_key" => ""}, as: :ssh_key))
         |> push_event("close-modal", %{id: "add-ssh-key-modal"})}

      {:error, %Changeset{} = changeset} ->
        {:noreply, assign(socket, :ssh_key_form, to_form(%{changeset | action: :insert}, as: :ssh_key))}

      {:error, :sign_in_requirement} ->
        {:noreply,
         assign(socket,
           flash_message:
             {"error",
              dgettext(
                "dashboard_auth",
                "Sign in with your organization's single sign-on and two-factor requirements before adding an SSH key."
              )}
         )}

      {:error, :too_many_keys} ->
        {:noreply,
         assign(socket,
           flash_message:
             {"error", dgettext("dashboard_auth", "You can add up to %{count} SSH keys.", count: UserSSHKey.max_keys())}
         )}

      {:error, _} ->
        {:noreply, assign(socket, fresh_session?: false)}
    end
  end

  def handle_event("remove_ssh_key", %{"id" => id}, socket) do
    %{current_user: user, current_user_session: session} = socket.assigns

    socket = push_event(socket, "close-modal", %{id: "remove-ssh-key-#{id}"})

    case UserSSHKey.delete(user, session, id) do
      {:ok, _} ->
        {:noreply,
         assign(socket,
           ssh_keys: UserSSHKey.list(user),
           flash_message: {"success", dgettext("dashboard_auth", "SSH key removed.")}
         )}

      {:error, :reauthentication_required} ->
        {:noreply, assign(socket, fresh_session?: false)}

      {:error, _} ->
        {:noreply, assign(socket, ssh_keys: UserSSHKey.list(user))}
    end
  end

  def handle_event("delete_user", %{"email" => email}, %{assigns: %{current_user: user}} = socket) do
    socket =
      if is_binary(email) and email != "" and email == user.email do
        case Accounts.delete_user(user) do
          {:ok, _} ->
            push_navigate(socket, to: ~p"/")

          {:error, :organization_has_members} ->
            socket
            |> push_event("close-modal", %{id: "delete-user-modal"})
            |> put_flash(:error, dgettext("dashboard_account", "Remove the other members before deleting your account."))
        end
      else
        error = dgettext("dashboard_account", "This email address doesn’t match your account.")
        email = if is_binary(email), do: email, else: ""
        assign(socket, delete_user_form: to_form(%{"email" => email}, id: "delete-user", errors: [email: {error, []}]))
      end

    {:noreply, socket}
  end

  def handle_event("close-delete-user-modal", _, socket) do
    socket =
      socket
      |> push_event("close-modal", %{id: "delete-user-modal"})
      |> assign(delete_user_form: to_form(%{"email" => ""}, id: "delete-user"))

    {:noreply, socket}
  end

  def handle_event("select_preferred_locale", %{"value" => [value]}, %{assigns: %{current_user: current_user}} = socket) do
    preferred_locale = if value == "browser", do: nil, else: value

    {:ok, _user} = Accounts.update_user_preferred_locale(current_user, preferred_locale)

    {:noreply, push_navigate(socket, to: ~p"/users/settings")}
  end

  attr(:preferred_locale_form, :any, required: true)

  def preferred_locale_section(assigns) do
    languages = [%{code: "browser", label: dgettext("dashboard_account", "Browser default")} | SharedLocale.languages()]
    assigns = assign(assigns, :languages, languages)

    ~H"""
    <.card_section data-part="dashboard-language-card-section">
      <div data-part="header">
        <span data-part="title">
          {dgettext("dashboard_account", "Dashboard language")}
        </span>
        <span data-part="subtitle">
          {dgettext("dashboard_account", "Choose your preferred dashboard language.")}
        </span>
      </div>
      <div data-part="content">
        <label data-part="select-label">
          {dgettext("dashboard_account", "Language")}
        </label>
        <.select
          id="dashboard-language-selection"
          field={@preferred_locale_form[:preferred_locale]}
          label={dgettext("dashboard_account", "Language")}
          on_value_change="select_preferred_locale"
        >
          <:item
            :for={lang <- @languages}
            value={lang.code}
            label={
              if Map.has_key?(lang, :native), do: "#{lang.native} (#{lang.label})", else: lang.label
            }
            icon="language"
          />
        </.select>
      </div>
    </.card_section>
    """
  end
end
