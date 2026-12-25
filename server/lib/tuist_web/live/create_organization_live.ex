defmodule TuistWeb.CreateOrganizationLive do
  @moduledoc false
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.AppAuthComponents

  alias Tuist.Accounts
  alias Tuist.Accounts.Account

  @impl true
  def mount(params, _session, socket) do
    form = to_form(Account.create_changeset(%Account{}, %{}))
    current_user = socket.assigns.current_user

    has_organizations =
      current_user
      |> Accounts.get_user_organization_accounts()
      |> Enum.any?()

    # Only a fixed sentinel is accepted, so the parameter can't redirect anywhere else.
    return_to =
      if params["return_to"] == "integration_installation", do: ~p"/integrations/installation"

    socket =
      assign(socket,
        form: form,
        has_organizations: has_organizations,
        return_to: return_to
      )

    {:ok, socket}
  end

  @impl true
  def render(assigns) do
    ~H"""
    <div id="create-organization">
      <div data-part="wrapper">
        <div data-part="frame">
          <div data-part="content">
            <.tuist_mark data-part="logo" aria-label={dgettext("dashboard_account", "Tuist Logo")} />
            <div data-part="dots">
              <.dots_light />
              <.dots_dark />
            </div>
            <div data-part="header">
              <h1 data-part="title">{dgettext("dashboard_account", "Create organization")}</h1>
              <span data-part="subtitle">
                {dgettext(
                  "dashboard_account",
                  "Create an organization to continue. Organizations let you group related projects"
                )}
              </span>
            </div>
            <.form
              data-part="form"
              for={@form}
              id="create-organization-form"
              phx-submit="create_organization"
            >
              <.text_input
                id="organization-name"
                field={@form[:name]}
                type="basic"
                label={dgettext("dashboard_account", "Name")}
                hint={
                  dgettext(
                    "dashboard_account",
                    "What's the name of your company or team? You can change this later in the settings"
                  )
                }
              />
              <div data-part="actions">
                <.button
                  :if={!@has_organizations and is_nil(@return_to)}
                  href={~p"/users/settings"}
                  variant="secondary"
                  label={dgettext("dashboard_account", "Personal settings")}
                />
                <.button
                  type="submit"
                  variant="primary"
                  label={dgettext("dashboard_account", "Continue")}
                />
                <.button
                  :if={@return_to}
                  href={@return_to}
                  variant="secondary"
                  label={dgettext("dashboard_account", "Cancel")}
                />
                <.button
                  :if={@has_organizations and is_nil(@return_to)}
                  navigate={~p"/dashboard"}
                  variant="secondary"
                  label={dgettext("dashboard_account", "Cancel")}
                />
              </div>
            </.form>
          </div>
        </div>
      </div>
      <div data-part="background">
        <div data-part="top-right-gradient"></div>
        <div data-part="bottom-left-gradient"></div>
        <div data-part="shell"><.shell /></div>
      </div>
      <.terms_and_privacy />
    </div>
    """
  end

  @impl true
  def handle_event("create_organization", %{"account" => %{"name" => name}}, socket) do
    case Accounts.create_organization(%{name: name, creator: socket.assigns.current_user}) do
      {:ok, organization} ->
        socket =
          if socket.assigns.return_to,
            do: redirect(socket, to: socket.assigns.return_to),
            else: push_navigate(socket, to: ~p"/projects/new?account_id=#{organization.account.id}")

        {:noreply, socket}

      {:error, %Ecto.Changeset{} = changeset} ->
        {:noreply, assign(socket, form: to_form(changeset))}

      _error ->
        {:noreply, socket}
    end
  end
end
