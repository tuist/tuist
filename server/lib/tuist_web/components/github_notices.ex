defmodule TuistWeb.Components.GitHubNotices do
  @moduledoc """
  What a page says when a feature that only works on GitHub can't work for the
  project because its repository isn't connected there.
  """
  use TuistWeb, :html
  use Noora

  attr :connection, :any, required: true, doc: "The project's VCS connection, or nil."
  attr :account_name, :string, required: true
  attr :connect_title, :string, required: true, doc: "Shown to a project without a repository."
  attr :origin_title, :string, required: true, doc: "Shown to a project connected to Origin."

  @doc """
  A project has one repository connection, so one connected to Origin can't
  connect GitHub as well and isn't offered to.
  """
  def github_only_notice(assigns) do
    ~H"""
    <.alert
      :if={is_nil(@connection) or @connection.provider != :github}
      id="github-only-notice"
      status="information"
      type="secondary"
      size="medium"
      data-part="github-connect-alert"
      title={if @connection, do: @origin_title, else: @connect_title}
    >
      <:action :if={is_nil(@connection)}>
        <.link_button
          href={~p"/#{@account_name}/settings/integrations"}
          target="_blank"
          label={dgettext("dashboard_projects", "Connect GitHub")}
          variant="secondary"
        >
          <:icon_right><.external_link /></:icon_right>
        </.link_button>
      </:action>
    </.alert>
    """
  end
end
