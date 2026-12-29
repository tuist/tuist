defmodule TuistWeb.API.Authorization.AuthorizationPlug do
  @moduledoc ~S"""
  A plug that authorizes API actions.
  """
  use TuistWeb, :controller

  alias Tuist.Authorization
  alias TuistWeb.Authentication
  alias TuistWeb.RateLimit

  @account_actions [:webhooks_update, :sandbox_settings_update, :agent_integrations_update, :images_update]

  def init(:run), do: :run
  def init(:bundle), do: :bundle
  def init(:cache), do: :cache
  def init(:preview), do: :preview
  def init(:artifact), do: :artifact
  def init(:test), do: :test
  def init(:build), do: :build
  def init(:automation_alert), do: :automation_alert
  def init({:account, :runners}), do: {:account, :runners}
  def init({:account, :runners, :update}), do: {:account, :runners, :update}
  def init({:account, :runners, :remote_build_write}), do: {:account, :runners, :remote_build_write}

  def init({:account, :account, action} = opts) when action in @account_actions, do: opts

  def init({:account, :sandboxes, :write}), do: {:account, :sandboxes, :write}
  def init({:account, :secrets, action} = opts) when action in [:read, :update], do: opts
  def init({:account, :audit_log, :read}), do: {:account, :audit_log, :read}
  def init({:project, :project, :update}), do: {:project, :project, :update}

  def init(opts) when is_list(opts) do
    opts
  end

  @project_categories [:run, :bundle, :cache, :preview, :artifact, :test, :build, :automation_alert]
  @account_categories [:runners]

  def call(conn, category) when category in @project_categories do
    authorize_project(conn, category)
  end

  def call(conn, {:account, category}) when category in @account_categories do
    authorize_account(conn, category)
  end

  def call(conn, {:account, :runners, action}) when action in [:update, :remote_build_write] do
    authorize_account(conn, :runners, action)
  end

  def call(conn, {:account, :account, action}) when action in @account_actions do
    authorize_account(conn, :account, action)
  end

  def call(conn, {:account, :sandboxes, :write}) do
    authorize_account(conn, :sandboxes, :write)
  end

  def call(conn, {:account, :secrets, action}) when action in [:read, :update] do
    authorize_account(conn, :secrets, action)
  end

  def call(conn, {:account, :audit_log, :read}), do: authorize_account(conn, :audit_log, :read)

  def call(conn, {:project, :project, action}) when action == :update do
    authorize_project(conn, :project, action: action)
  end

  def call(conn, opts) do
    :cache = Keyword.fetch!(opts, :category)
    authorize_project(conn, :cache, opts)
  end

  def authorize_project(%{assigns: %{selected_project: selected_project}} = conn, category, opts \\ []) do
    action = Keyword.get(opts, :action, get_action(conn))
    subject = Authentication.authenticated_subject(conn)

    authorized? = authorize(subject, action, selected_project, category)

    if authorized? do
      conn
    else
      deny(conn, subject, action, category)
    end
  end

  defp authorize_account(%{assigns: %{selected_account: selected_account}} = conn, category, action \\ nil) do
    action = action || get_action(conn)
    subject = Authentication.authenticated_subject(conn)

    if authorize(subject, action, selected_account, category) do
      conn
    else
      deny(conn, subject, action, category)
    end
  end

  defp deny(conn, subject, action, category) do
    case RateLimit.Authorization.hit(conn) do
      {:allow, _count} ->
        conn
        |> put_status(:forbidden)
        |> json(%{message: denial_message(conn, subject, action, category)})
        |> halt()

      {:deny, milliseconds_until_next_window} ->
        conn
        |> put_resp_header("retry-after", Integer.to_string(ceil(milliseconds_until_next_window / 1000)))
        |> put_resp_header("x-tuist-throttle-reason", "authorization")
        |> put_status(:too_many_requests)
        |> json(%{message: "You have made too many unauthorized requests. Please try again later."})
        |> halt()
    end
  end

  # Kept the same as the cache nodes' refusal in Kura's `auth/policy.rs`:
  # `tuist clean --remote` reaches either one and prints what it answers.
  defp denial_message(%{assigns: %{selected_project: project}}, _subject, :clean, :cache) do
    "Cleaning the remote cache is not allowed: this credential cannot clean '#{project.account.name}/#{project.name}'. If this runs in CI, remove `tuist clean --remote` from the pipeline: `tuist cache` uploads only what is missing. To clean on purpose, use a project token, or an account token with the project:cache:write scope. Organization members with cache write access can also clean, unless the account only accepts uploads from CI and account tokens."
  end

  defp denial_message(_conn, subject, action, category) do
    "#{subject_name(subject)} is not authorized to #{action} #{category}"
  end

  defp subject_name(%{account: %{name: name}}), do: name
  defp subject_name(_subject), do: "The authenticated subject"

  def authorize(subject, action, project, category) do
    category
    |> authorization_action(action)
    |> Authorization.authorize(subject, project)
    |> Kernel.==(:ok)
  end

  defp authorization_action(:cache, action), do: authorization_action(:project, :"cache_#{action}")
  defp authorization_action(category, action), do: :"#{category}_#{action}"

  defp get_action(conn) do
    case conn.method do
      "POST" -> :create
      "GET" -> :read
      "PUT" -> :update
      "PATCH" -> :update
      "DELETE" -> :delete
    end
  end
end
