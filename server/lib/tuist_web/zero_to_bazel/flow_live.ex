defmodule TuistWeb.ZeroToBazel.FlowLive do
  @moduledoc """
  Zero to Bazel's signed-in flow, outside the Tuist dashboard: sign in with
  GitHub, connect a model, pick the account and repository and consent
  (`:start`), then watch a run's checks and approve its pull request
  (`:run`). Progress comes from the run's row and its PubSub topic, so a
  reload or a reconnect after a deploy shows where it is.
  """
  use TuistWeb, :live_view

  import TuistWeb.AppAuthComponents, only: [terms_and_privacy: 1]
  import TuistWeb.ZeroToBazel.Layouts, only: [journey: 1]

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
  def mount(_params, _session, %{assigns: %{current_user: user, live_action: action}} = socket) do
    if not BazelMigrations.enabled?(user), do: raise(NotFoundError)

    if (action == :start and user) && accounts(user) == [] do
      {:ok, redirect(socket, to: ~p"/organizations/new")}
    else
      {:ok,
       assign(socket,
         head_title: "Start your migration · Zero to Bazel",
         head_description: TuistWeb.ZeroToBazel.LandingHTML.description(),
         canonical_url: ZeroToBazel.landing_url(),
         noindex: true
       )}
    end
  end

  @impl true
  def handle_params(params, _uri, %{assigns: %{live_action: :start}} = socket) do
    case socket.assigns.current_user do
      nil ->
        {:noreply, assign(socket, github_url: Authentication.login_path(~p"/users/auth/github", @start_path))}

      user ->
        accounts = socket.assigns[:accounts] || accounts(user)
        account = socket.assigns[:account] || Enum.find(accounts, &(&1.name == params["account"])) || List.first(accounts)
        providers = ModelKeys.providers()
        model_provider = ModelKeys.provider(user)

        {:noreply,
         socket
         |> assign_new(:repositories, fn -> repositories(account) end)
         |> assign_new(:form, fn -> new_form(%{}) end)
         |> assign_new(:consent, fn -> false end)
         |> assign_new(:consent_error, fn -> false end)
         |> assign_new(:start_error, fn -> false end)
         |> assign(
           accounts: accounts,
           account: account,
           providers: providers,
           selected_provider:
             Enum.find(providers, &(to_string(&1.id) == params["provider"])) || socket.assigns[:selected_provider],
           model_provider: model_provider,
           wizard_step: wizard_step(params, model_provider),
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
         inspected_check: nil,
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
  def handle_event("step", %{"step" => step}, socket) when step in ~w(model repository review) do
    {:noreply, push_patch(socket, to: ~p"/zero-to-bazel/start?#{[step: step]}")}
  end

  def handle_event("inspect", %{"check" => key}, socket) do
    inspected = if Enum.any?(checks(socket.assigns.migration), &(&1.key == key)), do: key
    {:noreply, assign(socket, inspected_check: inspected)}
  end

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
             start_error: true,
             wizard_step: "repository"
           )}
      end
    else
      {:noreply, assign(socket, form: new_form(attrs), consent_error: true, wizard_step: "review")}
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

    [personal | organizations]
    |> Enum.uniq_by(& &1.id)
    |> Enum.filter(&(Authorization.authorize(:project_create, user, &1) == :ok))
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

  defp wizard_step(_params, nil), do: "model"
  defp wizard_step(%{"step" => step}, _provider) when step in ~w(model repository review), do: step
  defp wizard_step(%{"provider" => _}, _provider), do: "model"
  defp wizard_step(_params, _provider), do: "repository"

  @checks [
    {"checkout", "Check out", "The consented commit, read with a token scoped to this repository."},
    {"reference", "Inspect project", "Identify the original sources or record CMake build actions."},
    {"migrate", "Migration", "The coding agent writes Bazel files. Only build files may change."},
    {"build", "Clean build", "Tuist applies the agent's diff to a fresh checkout and builds with no cache."},
    {"test", "Tests", "Runs the ported tests with Bazel."},
    {"parity", "Compare builds", "Check source inputs or compare compile and link actions for CMake."},
    {"control", "Control", "A broken source file must break the build."},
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
  defp detail("reference", %{"sources" => n}), do: "#{n} source files detected"
  defp detail("reference", %{"targets" => t, "tests" => n}), do: "#{t} targets, #{n} CTest tests"
  defp detail("migrate", %{"files" => f, "source_edits" => 0}), do: "#{f} build files, no source edits"
  defp detail("migrate", %{"files" => f, "source_edits" => s}), do: "#{f} files, #{s} source edits"
  defp detail("migrate", %{"agent" => "running"}), do: "The agent is working…"
  defp detail("migrate", %{"agent" => "done"}), do: "The agent finished; checking its diff…"
  defp detail("build", %{"seconds" => s}), do: "Built in #{s}s"
  defp detail("test", %{"passed" => p, "total" => t}), do: "#{p} of #{t} tests passed"
  defp detail("parity", %{"sources" => 0}), do: "Tuist couldn't identify any source files to compare."
  defp detail("parity", %{"sources" => n, "missing" => m}), do: "Bazel used #{n - m} of #{n} detected source files"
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
    <.journey id="zero-to-bazel-start" step="github" scene="github">
      <p class="eyebrow">01 / 05</p>
      <h1 tabindex="-1">Sign in to Tuist</h1>
      <p class="intro">Use the GitHub account that has access to your repository.</p>
      <.flash_message flash={@flash} />
      <section id="zero-to-bazel-step-github">
        <Noora.Button.button
          id="zero-to-bazel-github"
          href={@github_url}
          label="Continue with GitHub"
        />
        <p class="hint">
          Tuist creates your account if you don't have one yet. No repository writes.
        </p>
        <.terms_and_privacy />
      </section>
      <a class="text-button" href={~p"/zero-to-bazel"}>← Back</a>
    </.journey>
    """
  end

  def render(%{live_action: :start} = assigns) do
    ~H"""
    <.journey id="zero-to-bazel-start" step={@wizard_step} scene={@wizard_step}>
      <p class="eyebrow">{step_number(@wizard_step)} / 05</p>
      <h1 tabindex="-1">{step_title(@wizard_step)}</h1>
      <.flash_message flash={@flash} />
      <ol class="setup-panels">
        <li id="zero-to-bazel-step-model" hidden={@wizard_step != "model"}>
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
              <button class="text-button" type="submit">Disconnect</button>
            </.form>
            <Noora.Button.button
              type="button"
              phx-click="step"
              phx-value-step="repository"
              label="Choose a repository"
            />
          <% else %>
            <p>
              Your provider bills your account for the agent's work.
            </p>
            <p class="hint" id="zero-to-bazel-start-locked">
              Connect a model first.
            </p>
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
                  <Noora.Button.button type="submit" label="Use this key" />
                </.form>
              <% nil -> %>
            <% end %>
          <% end %>
        </li>

        <li id="zero-to-bazel-step-github-app" hidden={@wizard_step != "repository"}>
          <details class="app-access">
            <summary>Missing a repository?</summary>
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
          </details>
        </li>

        <li id="zero-to-bazel-step-start" hidden={@wizard_step == "model"}>
          <p :if={@model_provider && @accounts == []}>
            None of your Tuist accounts lets you create projects.
          </p>
          <.form
            :if={@model_provider && @accounts != []}
            for={@form}
            id="zero-to-bazel-form"
            phx-change="change"
            phx-submit="start"
            novalidate
          >
            <p :if={@start_error or @consent_error} id="zero-to-bazel-start-error" role="alert">
              Migration not started. Correct the errors below and try again.
            </p>
            <fieldset hidden={@wizard_step != "repository"}>
              <legend class="sr-only">Choose your repository and Tuist project</legend>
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
                Use lowercase letters, numbers and hyphens.
              </p>
              <p class="hint">
                Choose a project that builds and runs tests on Linux. Xcode builds require macOS.
              </p>
              <div class="actions">
                <button class="text-button" type="button" phx-click="step" phx-value-step="model">← Back</button>
                <Noora.Button.button
                  type="button"
                  phx-click="step"
                  phx-value-step="review"
                  label="Review migration"
                />
              </div>
            </fieldset>

            <div id="zero-to-bazel-consent" hidden={@wizard_step != "review"}>
              <dl class="review-summary">
                <dt>Repository</dt><dd>
                  {@form[:repository].value || first_repository(@repositories)}
                </dd>
                <dt>Branch</dt><dd>{@form[:base_branch].value}</dd>
                <dt>Tuist project</dt><dd>{@account.name}/{@form[:project_name].value}</dd>
              </dl>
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
              <label class="consent-label">
                <input
                  type="checkbox"
                  name="consent"
                  value="true"
                  id="zero-to-bazel-consent-checkbox"
                  checked={@consent}
                /> I agree to share this repository with the coding agent for this run.
              </label>
              <p :if={@consent_error} role="alert">Agree to share the repository to start.</p>

              <.terms_and_privacy />
              <div class="actions">
                <button class="text-button" type="button" phx-click="step" phx-value-step="repository">← Back</button>
                <Noora.Button.button
                  label="Start migration"
                  type="submit"
                  id="zero-to-bazel-submit"
                  phx-disable-with="Starting migration…"
                />
              </div>
            </div>
          </.form>
        </li>
      </ol>

      <details :if={@migrations != []} id="zero-to-bazel-runs">
        <summary>Your previous runs <span>{length(@migrations)}</span></summary>
        <ul>
          <li :for={m <- @migrations}>
            <.link navigate={~p"/zero-to-bazel/runs/#{m.id}"}>{m.repository}</.link>
            <span>· {m.status}</span>
          </li>
        </ul>
      </details>
    </.journey>
    """
  end

  def render(%{live_action: :run} = assigns) do
    checks = checks(assigns.migration)

    live_check =
      Enum.find(checks, &(&1.state in ~w(running fail))) || Enum.find(checks, &(&1.state == "pending")) ||
        List.last(checks)

    active = Enum.find(checks, &(&1.key == assigns.inspected_check)) || live_check
    trail = get_in(assigns.migration.steps, ["agent_progress", "trail"]) || []

    agent =
      assigns.migration.status == "running" and live_check.key == "migrate" and live_check.state == "running" and
        get_in(assigns.migration.steps, ["migrate", "detail", "agent"]) != "done"

    assigns =
      assign(assigns,
        checks: checks,
        active_check: active,
        live_check: live_check,
        agent: agent,
        visual: agent && get_in(assigns.migration.steps, ["agent_progress", "visual"]),
        trail: trail,
        completed: Enum.count(checks, &(&1.state == "pass"))
      )

    ~H"""
    <.journey
      id="zero-to-bazel-run"
      step="run"
      scene={run_scene(@migration, @live_check)}
    >
      <p class="repository-context">
        {@migration.repository} · {@migration.base_branch} → {@account.name}/{@migration.project_name}
      </p>
      <section class="run-stage" aria-live="polite" aria-atomic="true">
        <ol :if={@agent and length(@trail) > 1} class="task-trail" aria-label="Recent agent tasks">
          <li :for={task <- @trail |> Enum.slice(1, 2) |> Enum.reverse()}>{task}</li>
        </ol>
        <div
          id="zero-to-bazel-particles"
          phx-update="ignore"
          class="particle-knot"
          aria-hidden="true"
          data-tool={@agent && @agent_activity && @agent_activity.tool}
          data-visual={@visual && Jason.encode!(@visual)}
          data-call={@agent && @agent_activity && @agent_activity.sequence}
          data-fragment={@agent && @agent_activity && Map.get(@agent_activity, :fragment)}
        >
        </div>
        <p class="eyebrow">{if @agent, do: "Coding agent", else: "Tuist"}</p>
        <h1 tabindex="-1" id="zero-to-bazel-agent-progress">
          {cond do
            @agent -> List.first(@trail) || "Migrating to Bazel"
            @migration.status == "running" -> @live_check.title
            true -> run_title(@migration.status)
          end}
        </h1>
      </section>
      <p :if={@agent && @agent_activity} id="zero-to-bazel-agent-activity">
        Last tool · {@agent_activity.tool}
      </p>
      <p :if={!@agent && @migration.status == "running"} class="run-context">
        {@live_check.detail || @live_check.desc}
      </p>
      <.flash_message flash={@flash} />
      <p class="connection-notice" role="status">
        Reconnecting… Your run continues. The latest state appears when the connection returns.
      </p>

      <div
        :if={@migration.status in ~w(verified publishing published failed)}
        id="zero-to-bazel-verdict"
        data-status={@migration.status}
        role="status"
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
            <a
              :if={@migration.pr_url}
              id="zero-to-bazel-pr"
              href={@migration.pr_url}
              target="_blank"
              rel="noopener noreferrer"
            >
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

      <details id="run-evidence">
        <summary>Tuist checks · {@completed} of {length(@checks)} passed</summary>
        <ol id="zero-to-bazel-checks">
          <li
            :for={c <- @checks}
            id={"zero-to-bazel-check-#{c.key}"}
            data-state={c.state}
          >
            <button
              type="button"
              phx-click="inspect"
              phx-value-check={c.key}
              aria-pressed={@active_check.key == c.key}
            >
              <span>{c.title}</span><span class="check-state">{state_label(c.state)}</span>
            </button>
          </li>
        </ol>

        <section id="zero-to-bazel-check-detail" class="check-detail" aria-live="polite">
          <div class="check-detail-heading">
            <h2>{@active_check.title}</h2><span>{state_label(@active_check.state)}</span>
          </div>
          <p>{@active_check.desc}</p>
          <p :if={@active_check.detail} class="evidence">{@active_check.detail}</p>
          <ol :if={@active_check.key == "migrate" && @trail != []} aria-label="Agent activity">
            <li :for={task <- Enum.reverse(@trail)}>{task}</li>
          </ol>
          <button
            :if={@inspected_check && @active_check.key != @live_check.key}
            type="button"
            class="text-button"
            phx-click="inspect"
            phx-value-check="live"
          >Return to live step →</button>
        </section>
      </details>

      <Noora.Button.button
        :if={@migration.status == "verified" and @migration.user_id == @current_user.id}
        phx-click="approve"
        id="zero-to-bazel-approve"
        label="Approve and open pull request"
      />
    </.journey>
    """
  end

  defp step_number("model"), do: "02"
  defp step_number("repository"), do: "03"
  defp step_number("review"), do: "04"
  defp step_title("model"), do: "Choose a model"
  defp step_title("repository"), do: "Choose a repository"
  defp step_title("review"), do: "Review your migration"
  defp first_repository([repository | _]), do: repository.full_name
  defp first_repository([]), do: "No repository selected"
  defp run_title("verified"), do: "All checks passed"
  defp run_title("published"), do: "Migration complete"
  defp run_title("failed"), do: "Migration stopped"
  defp run_title("publishing"), do: "Opening your pull request"
  defp run_title("queued"), do: "Migration queued"
  defp run_title(_), do: "Migrating to Bazel"
  defp run_scene(%{status: status}, _check) when status in ~w(failed verified publishing published), do: status
  defp run_scene(_migration, check), do: check.key

  attr :field, Phoenix.HTML.FormField, required: true

  defp field_errors(assigns) do
    ~H"""
    <span :for={{msg, _} <- @field.errors}>{msg}</span>
    """
  end
end
