defmodule TuistWeb.ZeroToBazel.FlowLive do
  @moduledoc """
  Zero to Bazel's signed-in flow, outside the Tuist dashboard: sign in with
  GitHub, connect a model, pick the account and repository and consent
  (`:start`), then watch a run's checks and approve its pull request
  (`:run`). Progress comes from the run's row and its PubSub topic, so a
  reload or a reconnect after a deploy shows where it is.
  """
  use TuistWeb, :live_view

  alias Tuist.Accounts
  alias Tuist.Authorization
  alias Tuist.BazelMigrations
  alias Tuist.BazelMigrations.BazelMigration
  alias Tuist.BazelMigrations.GitHubApp
  alias Tuist.BazelMigrations.ModelKeys
  alias Tuist.VCS.RepositoryBroker
  alias TuistWeb.Authentication
  alias TuistWeb.Errors.NotFoundError
  alias TuistWeb.ZeroToBazel

  @start_path "/zero-to-bazel/start"

  @impl true
  def mount(_params, _session, socket) do
    if not BazelMigrations.enabled?(socket.assigns.current_user), do: raise(NotFoundError)

    {:ok,
     assign(socket,
       head_title: "Start your migration · Zero to Bazel",
       head_description: TuistWeb.ZeroToBazel.LandingHTML.description(),
       canonical_url: ZeroToBazel.landing_url(),
       noindex: true
     )}
  end

  @impl true
  def handle_params(params, _uri, %{assigns: %{live_action: :start}} = socket) do
    case socket.assigns.current_user do
      nil ->
        {:noreply, assign(socket, github_url: Authentication.login_path(~p"/users/auth/github", @start_path))}

      user ->
        accounts = accounts(user)
        account = Enum.find(accounts, &(&1.name == params["account"])) || List.first(accounts)
        providers = ModelKeys.providers()

        {:noreply,
         assign(socket,
           accounts: accounts,
           account: account,
           repositories: repositories(account),
           form: new_form(%{}),
           consent: false,
           consent_error: false,
           start_error: false,
           providers: providers,
           selected_provider: Enum.find(providers, &(to_string(&1.id) == params["provider"])),
           model_provider: ModelKeys.provider(user),
           migrations: BazelMigrations.list(accounts),
           github_app_configured: GitHubApp.configured?(),
           github_app_install_url: GitHubApp.configured?() && GitHubApp.install_url()
         )}
    end
  end

  def handle_params(%{"id" => id}, _uri, %{assigns: %{live_action: :run}} = socket) do
    with %Accounts.User{} = user <- socket.assigns.current_user,
         {:ok, migration} <- BazelMigrations.get(id),
         {:ok, account} <- Accounts.get_account_by_id(migration.account_id),
         :ok <- Authorization.authorize(:project_create, user, account) do
      if connected?(socket) && socket.assigns[:migration] == nil, do: BazelMigrations.subscribe(migration.id)

      {:noreply,
       assign(socket,
         migration: migration,
         account: account,
         agent_activity: socket.assigns[:agent_activity],
         head_title: "#{migration.repository} · Zero to Bazel"
       )}
    else
      nil ->
        {:noreply, redirect(socket, to: Authentication.login_path(~p"/users/auth/github", "/zero-to-bazel/runs/#{id}"))}

      _ ->
        raise NotFoundError
    end
  end

  @impl true
  def handle_event("change", %{"migration" => %{"account" => name} = attrs} = params, socket) do
    socket = assign(socket, form: new_form(attrs), consent: params["consent"] == "true")

    case Enum.find(socket.assigns.accounts, &(&1.name == name)) do
      %{id: id} = account when id != socket.assigns.account.id ->
        {:noreply, assign(socket, account: account, repositories: repositories(account))}

      _ ->
        {:noreply, socket}
    end
  end

  def handle_event("start", %{"migration" => attrs} = params, socket) do
    %{account: account, current_user: user} = socket.assigns

    if params["consent"] == "true" do
      case BazelMigrations.start(account, user, attrs) do
        {:ok, migration} ->
          {:noreply, push_navigate(socket, to: ~p"/zero-to-bazel/runs/#{migration.id}")}

        {:error, changeset} ->
          {:noreply,
           assign(socket,
             form: to_form(changeset, as: :migration, action: :validate),
             consent_error: false,
             start_error: true
           )}
      end
    else
      {:noreply, assign(socket, form: new_form(attrs), consent_error: true)}
    end
  end

  def handle_event("approve", _params, %{assigns: %{migration: migration, current_user: user}} = socket) do
    case BazelMigrations.approve(migration, user) do
      {:ok, migration} ->
        {:noreply, assign(socket, migration: migration)}

      {:error, :repository_write_denied} ->
        {:noreply,
         put_flash(socket, :error, "You need write access to the repository on GitHub to open the pull request.")}

      {:error, _} ->
        {:noreply, put_flash(socket, :error, "Only the person who started this run can approve it.")}
    end
  end

  @impl true
  def handle_info({:bazel_migration, migration}, socket), do: {:noreply, assign(socket, migration: migration)}

  def handle_info({:bazel_migration_agent, activity}, socket), do: {:noreply, assign(socket, agent_activity: activity)}

  # The user's own account and the organizations where they can create projects.
  defp accounts(user) do
    personal = Accounts.get_account_from_user(user)
    organizations = Enum.map(Accounts.get_user_organization_accounts(user), & &1.account)

    Enum.filter([personal | organizations], &(Authorization.authorize(:project_create, user, &1) == :ok))
  end

  # The account's GitHub App repositories when it has an installation; a
  # free-text field otherwise.
  defp repositories(nil), do: []

  defp repositories(account) do
    case RepositoryBroker.list(account) do
      {:ok, repositories} -> Enum.sort_by(repositories, &String.downcase(&1.full_name))
      _ -> []
    end
  end

  defp new_form(attrs), do: to_form(BazelMigration.create_changeset(attrs), as: :migration)

  @checks [
    {"checkout", "Check out", "The consented commit, read with a token scoped to this repository."},
    {"reference", "CMake reference", "Builds the project as it is and records every compile and link action."},
    {"migrate", "Migration", "The coding agent writes Bazel files. Only build files may change."},
    {"build", "Clean build", "Tuist applies the agent's diff to a fresh checkout and builds with no cache."},
    {"test", "Tests", "Runs the ported tests with Bazel."},
    {"parity", "Same actions as CMake", "Compiler and linker flags, sources and outputs match the reference."},
    {"control", "Control", "A broken library source must break the build."},
    {"cache", "Remote cache hit", "A second, clean checkout must get every action from your Tuist cache."}
  ]

  defp checks(migration) do
    Enum.map(@checks, fn {key, title, desc} ->
      entry = migration.steps[key] || %{}

      %{
        key: key,
        title: title,
        desc: desc,
        state: entry["state"] || "pending",
        detail: detail(key, entry["detail"] || %{})
      }
    end)
  end

  defp detail("checkout", %{"sha" => sha}), do: "Commit #{sha}"
  defp detail("reference", %{"targets" => t, "tests" => n}), do: "#{t} targets, #{n} CTest tests"
  defp detail("migrate", %{"files" => f, "source_edits" => 0}), do: "#{f} build files, no source edits"
  defp detail("migrate", %{"files" => f, "source_edits" => s}), do: "#{f} files, #{s} source edits"
  defp detail("migrate", %{"agent" => "running"}), do: "The agent is working…"
  defp detail("migrate", %{"agent" => "done"}), do: "The agent finished; checking its diff…"
  defp detail("build", %{"seconds" => s}), do: "Built in #{s}s"
  defp detail("test", %{"passed" => p, "total" => t}), do: "#{p} of #{t} tests passed"
  defp detail("parity", %{"differences" => d}) when is_integer(d), do: "#{d} differences"
  defp detail("control", %{"file" => f}) when is_binary(f), do: "Broke #{f}; the build failed as expected"
  defp detail("cache", %{"phase" => "producer"}), do: "First checkout building and uploading…"
  defp detail("cache", %{"phase" => "consumer"}), do: "Second checkout building from the cache…"

  defp detail("cache", %{"phase" => "mutation", "hits" => h, "actions" => n}),
    do: "#{h} of #{n} from cache; changing one file…"

  defp detail("cache", %{"hits" => h, "actions" => n, "changed_file_missed" => m}),
    do: "#{h} of #{n} actions from cache · the changed file #{if m, do: "missed", else: "did not miss"}"

  defp detail(_, %{"reason" => reason}), do: String.replace(reason, "_", " ")
  defp detail(_, _), do: nil

  defp state_label("pass"), do: "Passed"
  defp state_label("fail"), do: "Failed"
  defp state_label("running"), do: "Running"
  defp state_label(_), do: "Waiting"

  defp provider_name(:openrouter), do: "your OpenRouter account"
  defp provider_name(:chatgpt), do: "your ChatGPT plan"
  defp provider_name(provider), do: "your #{ModelKeys.provider_name(provider)} API key"

  defp sign_in_path(:openrouter), do: ~p"/zero-to-bazel/openrouter/connect"
  defp sign_in_path(:chatgpt), do: ~p"/zero-to-bazel/chatgpt/connect?#{[return_to: @start_path]}"

  defp flash_message(assigns) do
    ~H"""
    <p :if={msg = Phoenix.Flash.get(@flash, :error)} role="alert">{msg}</p>
    <p :if={msg = Phoenix.Flash.get(@flash, :info)} role="status">{msg}</p>
    """
  end

  @impl true
  def render(%{live_action: :start, current_user: nil} = assigns) do
    ~H"""
    <main id="zero-to-bazel-start">
      <h1>Start your migration</h1>
      <.flash_message flash={@flash} />
      <ol>
        <li id="zero-to-bazel-step-github">
          <h2>Sign in with GitHub</h2>
          <p>Tuist creates your account if you don't have one yet.</p>
          <a id="zero-to-bazel-github" href={@github_url}>Continue with GitHub</a>
        </li>
        <li>
          <h2>Connect a model</h2>
        </li>
        <li>
          <h2>Start the migration</h2>
        </li>
        <li>
          <h2>Your pull request and Tuist project</h2>
        </li>
      </ol>
    </main>
    """
  end

  def render(%{live_action: :start} = assigns) do
    ~H"""
    <main id="zero-to-bazel-start">
      <h1>Start your migration</h1>
      <.flash_message flash={@flash} />
      <ol>
        <li id="zero-to-bazel-step-github">
          <h2>Signed in to Tuist</h2>
          <p>As {@current_user.email}.</p>
        </li>

        <li id="zero-to-bazel-step-model">
          <h2>Connect a model</h2>
          <%= if @model_provider do %>
            <p id="zero-to-bazel-model-connected">
              Connected to {provider_name(@model_provider)}. The agent's model usage is billed
              to your account there, and only for your own runs.
            </p>
            <.form
              :if={@model_provider != :chatgpt}
              for={%{}}
              action={~p"/zero-to-bazel/model-key"}
              method="delete"
              id="zero-to-bazel-disconnect-model"
            >
              <button type="submit">Disconnect</button>
            </.form>
          <% else %>
            <p>
              The coding agent runs on your own model account, so Tuist pays for no model
              usage and you control the spending limit.
            </p>
            <p>Choose where the model runs:</p>
            <ul id="zero-to-bazel-providers">
              <li :for={provider <- @providers}>
                <.link
                  id={"zero-to-bazel-provider-#{provider.id}"}
                  patch={~p"/zero-to-bazel/start?#{[provider: provider.id]}"}
                  aria-current={@selected_provider && @selected_provider.id == provider.id && "true"}
                >
                  {provider.name}
                </.link>
              </li>
            </ul>
            <%= case @selected_provider do %>
              <% %{connect: :sign_in} = provider -> %>
                <a
                  id={"zero-to-bazel-connect-#{provider.id}"}
                  href={sign_in_path(provider.id)}
                  data-oai-siwc-button={provider.id == :chatgpt}
                >
                  Continue with {provider.name}
                </a>
              <% %{connect: :key} = provider -> %>
                <p>
                  {provider.name} has no sign-in for other apps, so create an API key at
                  <a
                    id="zero-to-bazel-key-url"
                    href={provider.key_url}
                    target="_blank"
                    rel="noopener noreferrer"
                  >
                    {URI.parse(provider.key_url).host}
                  </a>
                  and paste it here. Tuist encrypts it, uses it only for your own runs, and
                  deletes it when you disconnect.
                </p>
                <.form
                  for={%{}}
                  as={:model_key}
                  action={~p"/zero-to-bazel/model-key"}
                  id="zero-to-bazel-model-key"
                >
                  <input type="hidden" name="model_key[provider]" value={provider.id} />
                  <label>
                    {provider.name} API key
                    <input
                      type="password"
                      name="model_key[key]"
                      autocomplete="off"
                      placeholder={provider.placeholder}
                      required
                    />
                  </label>
                  <button type="submit">Use this key</button>
                </.form>
              <% nil -> %>
            <% end %>
          <% end %>
        </li>

        <li id="zero-to-bazel-step-github-app">
          <h2>Give Tuist access to the repository</h2>
          <%= if @github_app_configured do %>
            <p>
              Install the Tuist Zero to Bazel GitHub app on the one repository you migrate.
              It can read the code and open the pull request, nothing else, and you can
              uninstall it once the pull request is open. In an organization, an owner may
              need to approve it.
            </p>
            <a id="zero-to-bazel-install-github-app" href={@github_app_install_url}>
              Install on GitHub
            </a>
          <% else %>
            <p>Coming soon.</p>
          <% end %>
        </li>

        <li id="zero-to-bazel-step-start">
          <h2>Start the migration</h2>
          <p :if={is_nil(@model_provider)} id="zero-to-bazel-start-locked">
            Connect a model first.
          </p>
          <p :if={@model_provider && @accounts == []}>
            None of your Tuist accounts lets you create projects.
          </p>
          <.form
            :if={@model_provider && @accounts != []}
            for={@form}
            id="zero-to-bazel-form"
            phx-change="change"
            phx-submit="start"
          >
            <p :if={@start_error or @consent_error} id="zero-to-bazel-start-error" role="alert">
              Migration not started. Correct the errors below and try again.
            </p>
            <label>
              Tuist account
              <select name="migration[account]" id="zero-to-bazel-account">
                <option :for={a <- @accounts} value={a.name} selected={a.id == @account.id}>
                  {a.name}
                </option>
              </select>
            </label>
            <label>
              GitHub repository
              <%= if @repositories != [] do %>
                <select name="migration[repository]" id="zero-to-bazel-repository">
                  <option
                    :for={repo <- @repositories}
                    value={repo.full_name}
                    selected={repo.full_name == @form[:repository].value}
                  >
                    {repo.full_name}
                  </option>
                </select>
              <% else %>
                <input
                  type="text"
                  name="migration[repository]"
                  id="zero-to-bazel-repository"
                  value={@form[:repository].value}
                  placeholder="owner/name"
                  required
                />
              <% end %>
              <.field_errors field={@form[:repository]} />
            </label>
            <label>
              Branch
              <input
                type="text"
                name="migration[base_branch]"
                id="zero-to-bazel-branch"
                value={@form[:base_branch].value}
                placeholder="main"
                required
              />
              <.field_errors field={@form[:base_branch]} />
            </label>
            <label>
              Tuist project to create
              <input
                type="text"
                name="migration[project_name]"
                id="zero-to-bazel-project"
                value={@form[:project_name].value}
                aria-describedby="zero-to-bazel-project-hint"
                required
              />
              <.field_errors field={@form[:project_name]} />
            </label>
            <p id="zero-to-bazel-project-hint">
              Project names use lowercase letters, numbers and hyphens, for example my-project.
            </p>

            <div id="zero-to-bazel-consent">
              <strong>What starting a run does</strong>
              <ul>
                <li>Checks the branch out once, with a read-only token scoped to this repository.</li>
                <li>
                  Runs Tuist's coding agent on {provider_name(@model_provider)}: the agent works in an
                  isolated Linux sandbox owned by {@account.name}, and the files it reads and the
                  output of its commands are sent to the model.
                </li>
                <li>Creates the Tuist project and stores build outputs in its cache.</li>
                <li>
                  Writes nothing to the repository. The pull request needs your separate
                  approval after every check passes.
                </li>
              </ul>
              <label>
                <input
                  type="checkbox"
                  name="consent"
                  value="true"
                  id="zero-to-bazel-consent-checkbox"
                  checked={@consent}
                /> I agree to share this repository with the coding agent for this run.
              </label>
              <p :if={@consent_error}>Agree to share the repository to start.</p>
            </div>

            <div>
              <button type="submit" id="zero-to-bazel-submit" phx-disable-with="Starting migration…">
                Start migration
              </button>
            </div>
          </.form>
        </li>

        <li id="zero-to-bazel-step-result">
          <h2>Your pull request and Tuist project</h2>
          <p>Once every check passes and you approve, the run links to both.</p>
        </li>
      </ol>

      <section :if={@migrations != []} id="zero-to-bazel-runs">
        <h2>Your runs</h2>
        <ul>
          <li :for={m <- @migrations}>
            <.link navigate={~p"/zero-to-bazel/runs/#{m.id}"}>{m.repository}</.link>
            <span>· {m.status}</span>
          </li>
        </ul>
      </section>
    </main>
    """
  end

  def render(%{live_action: :run} = assigns) do
    assigns = assign(assigns, checks: checks(assigns.migration))

    ~H"""
    <main id="zero-to-bazel-run">
      <p>
        {@migration.repository} · {@migration.base_branch} → {@account.name}/{@migration.project_name}
      </p>
      <h1>Migrating to Bazel</h1>
      <p>
        Every check below is Tuist's own, run from a clean checkout. None of it is the
        agent's report.
      </p>
      <.flash_message flash={@flash} />

      <div
        :if={@migration.status in ~w(verified publishing published failed)}
        id="zero-to-bazel-verdict"
        data-status={@migration.status}
      >
        <%= case @migration.status do %>
          <% "failed" -> %>
            {@migration.error || "A check failed. No pull request will be offered."}
          <% "verified" -> %>
            Every check passed. Review the evidence, then approve to open the pull request.
            <span :if={@migration.error}>{@migration.error}</span>
          <% "publishing" -> %>
            Approved. Opening the pull request…
          <% "published" -> %>
            Your pull request is ready to merge.
            <a :if={@migration.pr_url} id="zero-to-bazel-pr" href={@migration.pr_url} target="_blank">
              Open the pull request on GitHub
            </a>
            <span :if={is_nil(@migration.pr_url)} id="zero-to-bazel-branch-name">
              Branch: {@migration.branch}
            </span>
            <a
              id="zero-to-bazel-project-link"
              href={~p"/#{@account.name}/#{@migration.project_name}"}
            >
              Open {@account.name}/{@migration.project_name} on Tuist
            </a>
        <% end %>
      </div>

      <ol id="zero-to-bazel-checks">
        <li
          :for={c <- @checks}
          id={"zero-to-bazel-check-#{c.key}"}
          data-state={c.state}
        >
          <strong>{c.title}</strong>
          <span>{state_label(c.state)}</span>
          <p>{c.desc}</p>
          <p :if={c.detail}>{c.detail}</p>
          <p
            :if={c.key == "migrate" and c.state == "running" and @agent_activity}
            id="zero-to-bazel-agent-activity"
          >
            {@agent_activity.tool}<code :if={@agent_activity.summary}>{@agent_activity.summary}</code>
          </p>
        </li>
      </ol>

      <button
        :if={@migration.status == "verified" and @migration.user_id == @current_user.id}
        phx-click="approve"
        id="zero-to-bazel-approve"
      >
        Approve and open pull request
      </button>
    </main>
    """
  end

  attr :field, Phoenix.HTML.FormField, required: true

  defp field_errors(assigns) do
    ~H"""
    <span :for={{msg, _} <- @field.errors}>{msg}</span>
    """
  end
end
