defmodule TuistWeb.SandboxSettingsLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  alias Tuist.Accounts
  alias Tuist.Authorization
  alias Tuist.FeatureFlags
  alias Tuist.Sandboxes.Concurrency
  alias TuistWeb.Errors.UnauthorizedError

  @impl true
  def mount(_params, _uri, %{assigns: %{selected_account: selected_account}} = socket) do
    authorize!(socket.assigns.current_user, selected_account)

    {:ok,
     socket
     |> assign_member_limits_form(Concurrency.change_member_limits(selected_account))
     |> assign(:head_title, "#{dgettext("dashboard_account", "Sandboxes")} · #{selected_account.name} · Tuist")}
  end

  @impl true
  def handle_event("update_member_limits", %{"member_limits" => params}, socket), do: save(socket, params)

  # Like the other settings toggles, flipping it saves at once. Turning it on
  # without a number saves nothing and asks for one; Save then stores both.
  def handle_event("toggle_member_limit", %{"checked" => checked}, socket),
    do: save(socket, %{"sandbox_member_limit_enabled" => checked})

  def handle_event("toggle_creator_only_access", %{"checked" => checked}, socket),
    do: save(socket, %{"sandbox_creator_only_access" => checked})

  # Rechecked against the account as stored, since mount's check is only
  # as fresh as the socket.
  defp save(socket, params) do
    {:ok, account} = Accounts.get_account_by_id(socket.assigns.selected_account.id)
    authorize!(socket.assigns.current_user, account)

    case Concurrency.update_member_limits(account, params, socket.assigns.current_user) do
      {:ok, account} ->
        {:noreply,
         socket
         |> assign(selected_account: account)
         |> assign_member_limits_form(Concurrency.change_member_limits(account))}

      {:error, changeset} ->
        {:noreply, assign_member_limits_form(socket, changeset)}
    end
  end

  # Organizations with sandboxes only: a personal account has one member.
  def available?(current_user, account) do
    Accounts.organization?(account) and
      Authorization.authorize(:account_sandbox_settings_update, current_user, account) == :ok and
      FeatureFlags.sandboxes_enabled?(account)
  end

  defp authorize!(current_user, account) do
    if not available?(current_user, account) do
      raise UnauthorizedError,
            dgettext("dashboard_account", "You are not authorized to perform this action.")
    end
  end

  defp assign_member_limits_form(socket, changeset),
    do:
      assign(socket,
        member_limits_form: to_form(changeset, as: "member_limits"),
        member_limit_enabled?: Ecto.Changeset.get_field(changeset, :sandbox_member_limit_enabled),
        creator_only_access?: Ecto.Changeset.get_field(changeset, :sandbox_creator_only_access)
      )
end
