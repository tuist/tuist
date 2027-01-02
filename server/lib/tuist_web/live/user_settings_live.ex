defmodule TuistWeb.UserSettingsLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import Phoenix.Component

  alias Ecto.Changeset
  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Accounts.UserMFA
  alias Tuist.Accounts.UserPasskey
  alias Tuist.Accounts.UserSSHKey
  alias Tuist.Environment
  alias Tuist.Locale, as: SharedLocale
  alias TuistWeb.Authentication

  @impl true
  def mount(_params, _session, socket) do
    pages = [
      {:general, dgettext("dashboard_account", "General"), "settings", ~p"/users/settings"},
      {:security, dgettext("dashboard_account", "Security"), "lock", ~p"/users/settings/security"},
      {:ssh_keys, dgettext("dashboard_account", "SSH keys"), "server", ~p"/users/settings/ssh-keys"}
    ]

    host = Environment.sandbox_ssh_host()
    pages = if host, do: pages, else: List.keydelete(pages, :ssh_keys, 0)

    case List.keyfind(pages, socket.assigns.live_action, 0) do
      nil ->
        {:ok, redirect(socket, to: ~p"/users/settings")}

      {action, title, _, _} ->
        {:ok,
         socket
         |> TuistWeb.LayoutLive.assign_latest_app_release()
         |> TuistWeb.LayoutLive.assign_personal_breadcrumbs()
         |> assign(:head_title, "#{title} · #{dgettext("dashboard_account", "Personal settings")} · Tuist")
         |> assign(pages: pages, page_title: title, ssh_host: host)
         |> assign(:flash_message, nil)
         |> assign_page(action, socket.assigns.current_user), layout: false}
    end
  end

  defp assign_page(socket, :general, current_user) do
    account = current_user.account

    rename_form =
      if account && Accounts.organization_deleted?(account), do: to_form(Account.update_changeset(account, %{}))

    socket
    |> assign(rename_account_form: rename_form, delete_user_form: to_form(%{"name" => ""}, id: "delete-user"))
    |> assign(preferred_locale_form: to_form(%{"preferred_locale" => current_user.preferred_locale || "browser"}))
  end

  defp assign_page(socket, :security, current_user) do
    socket
    |> assign(passkeys_enabled?: TuistWeb.UserPasskeyController.enabled?(), mfa_secret: nil)
    |> assign(:fresh_session?, UserMFA.fresh_session?(socket.assigns.current_user_session, current_user))
    |> assign(:mfa_enabled?, UserMFA.enabled?(current_user))
    |> assign(:passkeys, UserPasskey.list(current_user))
  end

  defp assign_page(socket, :ssh_keys, current_user) do
    socket
    |> assign(:fresh_session?, UserMFA.fresh_session?(socket.assigns.current_user_session, current_user))
    |> assign(:ssh_keys, UserSSHKey.list(current_user))
    |> assign(:ssh_key_form, to_form(%{"name" => "", "public_key" => ""}, as: :ssh_key))
  end

  @impl true
  def handle_event("delete_user", %{"name" => name}, %{assigns: %{current_user: %{account: nil} = user}} = socket) do
    with true <- name == user.email,
         {:ok, _} <- Accounts.delete_identity(user, socket.assigns.current_user_session, transport_pid(socket)) do
      {:noreply, redirect(socket, to: ~p"/")}
    else
      reason ->
        message =
          case reason do
            false ->
              dgettext("dashboard_account", "Enter your email address to confirm.")

            {:error, :last_admin} ->
              dgettext("dashboard_account", "Make another member an admin in each organization first.")

            {:error, :dependent_credentials} ->
              dgettext("dashboard_account", "Revoke your agent registrations and API tokens first.")

            _ ->
              dgettext("dashboard_account", "Sign in again before deleting your account.")
          end

        form = to_form(%{"name" => name}, id: "delete-user", errors: [name: {message, []}])
        {:noreply, assign(socket, delete_user_form: form)}
    end
  end

  def handle_event("delete_user", %{"name" => name}, socket) do
    user = socket.assigns.current_user

    with %Account{id: id} <- user.account,
         %Account{id: ^id, name: ^name} = account <- Accounts.get_account_from_user(user),
         :ok <- Authentication.authorize_personal_deletion(socket, account),
         {:ok, _} <- Accounts.delete_user(%{user | account: account}) do
      {:noreply, redirect(socket, to: ~p"/")}
    else
      {:error, :organization_has_members} ->
        {:noreply,
         socket
         |> push_event("close-modal", %{id: "delete-user-modal"})
         |> put_flash(:error, dgettext("dashboard_account", "Remove the other members before deleting your account."))}

      {:error, :sign_in_required} ->
        {:noreply, redirect(socket, to: ~p"/#{user.account.name}/settings")}

      {:error, :dependent_credentials} ->
        message = dgettext("dashboard_account", "Rotate or revoke the API keys you created in other organizations first.")
        form = to_form(%{"name" => name}, id: "delete-user", errors: [name: {message, []}])
        {:noreply, assign(socket, delete_user_form: form)}

      _ ->
        form =
          to_form(%{"name" => name},
            id: "delete-user",
            errors: [name: {dgettext("dashboard_account", "Enter your current username."), []}]
          )

        {:noreply, assign(socket, delete_user_form: form)}
    end
  end

  def handle_event("close-delete-user-modal", _, socket) do
    {:noreply,
     socket
     |> push_event("close-modal", %{id: "delete-user-modal"})
     |> assign(delete_user_form: to_form(%{"name" => ""}, id: "delete-user"))}
  end

  def handle_event("rename_account", %{"account" => %{"name" => name}}, socket) do
    user = socket.assigns.current_user

    with %Account{id: id} <- user.account,
         %Account{id: ^id, organization_deleted_at: %DateTime{}} = account <- Accounts.get_account_from_user(user),
         {:ok, _} <- Accounts.update_account(account, %{name: name}) do
      {:noreply, redirect(socket, to: ~p"/users/settings")}
    else
      {:error, %Changeset{} = changeset} -> {:noreply, assign(socket, rename_account_form: to_form(changeset))}
      _ -> {:noreply, socket}
    end
  end

  def handle_event("close-rename-account-modal", _, socket) do
    {:noreply, push_event(socket, "close-modal", %{id: "rename-account-modal"})}
  end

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

      {:error, :too_many_keys} ->
        message = dgettext("dashboard_auth", "You can add up to %{count} SSH keys.", count: UserSSHKey.max_keys())
        form = to_form(params, as: :ssh_key, errors: [base: {message, []}])
        {:noreply, assign(socket, ssh_key_form: form, flash_message: nil)}

      {:error, _} ->
        {:noreply, assign(socket, fresh_session?: false)}
    end
  end

  def handle_event("remove_ssh_key", %{"id" => id}, %{assigns: %{ssh_key_form: form}} = socket) do
    %{current_user: user, current_user_session: session} = socket.assigns

    socket = push_event(socket, "close-modal", %{id: "remove-ssh-key-#{id}"})

    case UserSSHKey.delete(user, session, id) do
      {:ok, _} ->
        {:noreply,
         assign(socket,
           ssh_keys: UserSSHKey.list(user),
           flash_message: {"success", dgettext("dashboard_auth", "SSH key removed.")},
           ssh_key_form: to_form(form.params, as: :ssh_key)
         )}

      {:error, :reauthentication_required} ->
        {:noreply, assign(socket, fresh_session?: false)}

      {:error, _} ->
        {:noreply, assign(socket, ssh_keys: UserSSHKey.list(user))}
    end
  end

  def handle_event("select_preferred_locale", %{"value" => [value]}, %{assigns: %{current_user: current_user}} = socket) do
    preferred_locale = if value == "browser", do: nil, else: value

    case Accounts.update_user_preferred_locale(current_user, preferred_locale) do
      {:ok, _user} -> {:noreply, redirect(socket, to: ~p"/users/settings")}
      {:error, _changeset} -> {:noreply, socket}
    end
  end

  defp deletion_warning(nil) do
    dgettext("dashboard_account", "You will lose access to all organizations. Their projects and history will remain.")
  end

  defp deletion_warning(account) do
    cond do
      Accounts.organization?(account) ->
        dgettext(
          "dashboard_account",
          "Deleting your account permanently deletes your organization %{name} and all its projects. Other organizations keep their previews.",
          name: account.name
        )

      Accounts.organization_deleted?(account) ->
        dgettext(
          "dashboard_account",
          "Deleting your account removes your sign-in. Other organizations keep their previews."
        )

      true ->
        dgettext(
          "dashboard_account",
          "Deleting your account permanently deletes your personal projects. Other organizations keep their previews."
        )
    end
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
