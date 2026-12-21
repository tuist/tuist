defmodule TuistWeb.ProjectTestSelectionSettingsLive do
  @moduledoc """
  The test selection run policy (`Tuist.TestImpactAnalysis.RunPolicy`): the
  long-lived branches and the ordered branch rules that decide, per CI run,
  which tests run and what level of coverage is collected. Every change is
  saved right away.
  """
  use TuistWeb, :live_view
  use Noora

  alias Tuist.Authorization
  alias Tuist.TestImpactAnalysis.RunPolicy
  alias Tuist.TestImpactAnalysis.Storage
  alias TuistWeb.Helpers.OpenGraph

  @modes RunPolicy.modes()
  @catch_all RunPolicy.catch_all()

  @impl true
  def mount(_params, _uri, %{assigns: %{selected_project: project, current_user: current_user}} = socket) do
    if not RunPolicy.enabled?(project),
      do: raise(TuistWeb.Errors.NotFoundError, dgettext("dashboard_projects", "Page not found."))

    if Authorization.authorize(:project_update, current_user, project) != :ok do
      raise TuistWeb.Errors.UnauthorizedError,
            dgettext("dashboard_projects", "You are not authorized to perform this action.")
    end

    socket =
      socket
      |> assign(:head_title, "#{dgettext("dashboard_projects", "Test selection")} · #{project.name} · Tuist")
      |> assign(
        OpenGraph.project_image_assigns(project,
          title: dgettext("dashboard_projects", "Test selection"),
          subtitle: dgettext("dashboard_projects", "Project settings")
        )
      )
      |> assign(:modes, @modes)
      |> assign_policy(RunPolicy.get(project))
      |> assign(:try_branch, "")
      |> assign(:branch_form, "")
      |> assign(:branch_form_error, nil)
      |> assign(:has_impact_runs?, has_impact_runs?(project))
      |> assign_rule_form(nil)

    {:ok, socket}
  end

  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  # Rules get ids for the page's events; the policy stores them in order.
  defp assign_policy(socket, policy) do
    rules =
      policy.rules
      |> Enum.with_index(1)
      |> Enum.map(fn {rule, id} -> %{id: id, branches: rule.branches, mode: rule.mode} end)

    assign(socket, long_lived_branches: policy.long_lived_branches, rules: rules, next_rule_id: length(rules) + 1)
  end

  # Saves the page's long-lived branches and rules as the project's policy,
  # or puts back what's stored when they're invalid.
  defp save(socket) do
    project = socket.assigns.selected_project

    attrs = %{
      long_lived_branches: socket.assigns.long_lived_branches,
      rules: Enum.map(socket.assigns.rules, &Map.take(&1, [:branches, :mode]))
    }

    case RunPolicy.update(project, attrs) do
      {:ok, _policy} ->
        socket

      {:error, _changeset} ->
        socket
        |> assign_policy(RunPolicy.get(project))
        |> put_flash(:error, dgettext("dashboard_projects", "The rules couldn't be saved."))
    end
  end

  @impl true
  def handle_event("close_branch_modal", _params, socket),
    do:
      {:noreply, socket |> assign(branch_form: "", branch_form_error: nil) |> close_modal("add-long-lived-branch-modal")}

  def handle_event("close_rule_modal", _params, socket), do: {:noreply, close_modal(socket, "rule-modal")}

  # Long-lived branches

  def handle_event("update_branch_form", %{"branch" => value}, socket),
    do: {:noreply, assign(socket, branch_form: value, branch_form_error: nil)}

  def handle_event("add_long_lived_branch", _params, socket) do
    branch = String.trim(socket.assigns.branch_form)

    cond do
      error = RunPolicy.pattern_error(branch, :long_lived) ->
        {:noreply, assign(socket, :branch_form_error, pattern_error_message(branch, error))}

      branch in socket.assigns.long_lived_branches ->
        {:noreply,
         assign(socket, :branch_form_error, dgettext("dashboard_projects", "This branch is already long-lived."))}

      true ->
        socket =
          socket
          |> update(:long_lived_branches, &(&1 ++ [branch]))
          |> save()
          |> assign(:branch_form, "")
          |> close_modal("add-long-lived-branch-modal")

        {:noreply, socket}
    end
  end

  # Noora's tag sends its dismiss value as `data`.
  def handle_event("remove_long_lived_branch", %{"data" => branch}, socket) do
    socket = socket |> update(:long_lived_branches, &List.delete(&1, branch)) |> save()

    {:noreply, socket}
  end

  # Rules

  def handle_event("open_rule_modal", _params, socket), do: {:noreply, assign_rule_form(socket, nil)}

  def handle_event("edit_rule", %{"id" => id}, socket) do
    rule = find_rule(socket, String.to_integer(id))

    {:noreply, socket |> assign_rule_form(rule) |> push_event("open-modal", %{id: "rule-modal"})}
  end

  def handle_event("update_rule_branches", %{"branches" => value}, socket),
    do: {:noreply, assign(socket, rule_form_branches: value, rule_form_error: nil)}

  def handle_event("update_rule_mode", %{"data" => value}, socket) when value in @modes,
    do: {:noreply, assign(socket, :rule_form_mode, value)}

  def handle_event("save_rule", _params, %{assigns: assigns} = socket) do
    editing = assigns.rule_form_id && find_rule(socket, assigns.rule_form_id)

    branches =
      if catch_all?(editing),
        do: [@catch_all],
        else:
          assigns.rule_form_branches
          |> String.split(",")
          |> Enum.map(&String.trim/1)
          |> Enum.reject(&(&1 == ""))

    if error = branches_error(branches, catch_all?(editing)) do
      {:noreply, assign(socket, :rule_form_error, error)}
    else
      rule = %{
        id: assigns.rule_form_id || assigns.next_rule_id,
        branches: branches,
        mode: assigns.rule_form_mode
      }

      socket =
        if editing do
          update(socket, :rules, &replace_rule(&1, rule))
        else
          # New rules go above the catch-all, which always stays last.
          socket
          |> update(:rules, fn rules -> List.insert_at(rules, -2, rule) end)
          |> update(:next_rule_id, &(&1 + 1))
        end

      {:noreply, socket |> save() |> close_modal("rule-modal")}
    end
  end

  def handle_event("move_rule", %{"id" => id, "direction" => direction}, socket) do
    id = String.to_integer(id)
    rules = socket.assigns.rules
    index = Enum.find_index(rules, &(&1.id == id))
    target = if direction == "up", do: index - 1, else: index + 1

    # The catch-all can't move, and nothing can move below it.
    if target < 0 or target >= length(rules) - 1 or catch_all?(Enum.at(rules, index)) do
      {:noreply, socket}
    else
      rule = Enum.at(rules, index)

      socket = socket |> assign(:rules, rules |> List.delete_at(index) |> List.insert_at(target, rule)) |> save()

      {:noreply, socket}
    end
  end

  def handle_event("delete_rule", %{"id" => id}, socket) do
    rule = find_rule(socket, String.to_integer(id))

    if catch_all?(rule) do
      {:noreply, socket}
    else
      socket = socket |> update(:rules, &List.delete(&1, rule)) |> save()

      {:noreply, socket}
    end
  end

  def handle_event("reset_rules", _params, socket) do
    project = socket.assigns.selected_project
    :ok = RunPolicy.reset(project)

    {:noreply, assign_policy(socket, RunPolicy.defaults(project.id))}
  end

  # Try a branch

  def handle_event("try_branch", %{"branch" => value}, socket), do: {:noreply, assign(socket, :try_branch, value)}

  defp assign_rule_form(socket, nil) do
    assign(socket,
      rule_form_id: nil,
      rule_form_branches: "",
      rule_form_mode: "select",
      rule_form_error: nil
    )
  end

  defp assign_rule_form(socket, rule) do
    assign(socket,
      rule_form_id: rule.id,
      rule_form_branches: Enum.join(rule.branches, ", "),
      rule_form_mode: rule.mode,
      rule_form_error: nil
    )
  end

  defp branches_error([], _catch_all?), do: dgettext("dashboard_projects", "Add at least one branch pattern.")

  defp branches_error(branches, catch_all?) do
    Enum.find_value(branches, fn branch ->
      cond do
        branch == @catch_all and not catch_all? ->
          dgettext("dashboard_projects", "The last rule already covers every other branch, so * can't be used here.")

        error = RunPolicy.pattern_error(branch, :rule) ->
          pattern_error_message(branch, error)

        true ->
          nil
      end
    end)
  end

  defp close_modal(socket, id), do: push_event(socket, "close-modal", %{id: id})

  # The setup guide shows until the project's first impact run.
  defp has_impact_runs?(project), do: Storage.any_run?(project.id)

  defp pattern_error_message(pattern, :unknown_token),
    do:
      dgettext(
        "dashboard_projects",
        "%{pattern} isn't a known token. Use {default_branch}, or {long_lived_branches} in rules.", pattern: pattern)

  defp pattern_error_message(pattern, :too_broad),
    do: dgettext("dashboard_projects", "%{pattern} would make every branch long-lived.", pattern: pattern)

  defp pattern_error_message(pattern, :too_long),
    do: dgettext("dashboard_projects", "%{pattern} is longer than 255 characters.", pattern: pattern)

  defp pattern_error_message(pattern, _error),
    do:
      dgettext(
        "dashboard_projects",
        "%{pattern} isn't a valid branch name or pattern. Branch names can't contain spaces or ~ ^ : [ \\ .., and * and ? are the only wildcards.",
        pattern: pattern
      )

  defp replace_rule(rules, rule), do: Enum.map(rules, &if(&1.id == rule.id, do: rule, else: &1))

  defp find_rule(socket, id), do: Enum.find(socket.assigns.rules, &(&1.id == id))

  @doc "Whether the project has the test selection settings tab."
  def enabled?(project), do: RunPolicy.enabled?(project)

  def catch_all?(nil), do: false
  def catch_all?(rule), do: rule.branches == [@catch_all]

  def branches_label([@catch_all]), do: dgettext("dashboard_projects", "All other branches")
  def branches_label(branches), do: Enum.join(branches, ", ")

  def mode_label("all"), do: dgettext("dashboard_projects", "Run all tests")
  def mode_label("all_record"), do: dgettext("dashboard_projects", "Run all tests, record evidence when needed")
  def mode_label("select"), do: dgettext("dashboard_projects", "Select tests")
  def mode_label("auto"), do: dgettext("dashboard_projects", "Let Tuist decide")

  def mode_description("all", _project),
    do:
      dgettext(
        "dashboard_projects",
        "Every test runs, with basic coverage per source file. Nothing is recorded per test."
      )

  def mode_description("all_record", project),
    do:
      dgettext(
        "dashboard_projects",
        "Every test runs. When the evidence that selection uses is missing, old or affected by a tracked file, the run also records what each test executed."
      ) <> " " <> recording_note(project)

  def mode_description("select", _project),
    do: dgettext("dashboard_projects", "Only tests affected by the change run, with basic coverage per source file.")

  def mode_description("auto", project),
    do:
      dgettext(
        "dashboard_projects",
        "When the evidence that selection uses needs refreshing, every test runs and records what it executed. Otherwise only the affected tests run."
      ) <> " " <> recording_note(project)

  defp recording_note(%{build_system: :xcode}),
    do: dgettext("dashboard_projects", "Swift Testing tests run one at a time while they record.")

  defp recording_note(%{build_system: :mix}),
    do: dgettext("dashboard_projects", "Mix test modules run one at a time while they record.")

  defp recording_note(%{build_system: :gradle}),
    do:
      dgettext(
        "dashboard_projects",
        "Tests that run at the same time in one JVM, with JUnit's parallel execution, aren't told apart."
      )

  defp recording_note(%{build_system: :cargo}),
    do: dgettext("dashboard_projects", "Each test runs in a process of its own while they record, still in parallel.")

  defp recording_note(_project), do: ""

  @docs "https://tuist.dev/en/docs/guides/features"

  def selective_testing_docs_url(%{build_system: :xcode}), do: "#{@docs}/selective-testing/generated-xcode-project"
  def selective_testing_docs_url(%{build_system: :mix}), do: "#{@docs}/selective-testing/elixir"
  def selective_testing_docs_url(%{build_system: :gradle}), do: "#{@docs}/selective-testing/gradle"
  def selective_testing_docs_url(%{build_system: :cargo}), do: "#{@docs}/selective-testing/rust"
  def selective_testing_docs_url(_project), do: "#{@docs}/selective-testing"

  def coverage_docs_url(%{build_system: :xcode}), do: "#{@docs}/test-code-coverage/xcode"
  def coverage_docs_url(%{build_system: :mix}), do: "#{@docs}/test-code-coverage/elixir"
  def coverage_docs_url(%{build_system: :gradle}), do: "#{@docs}/test-code-coverage/gradle"
  def coverage_docs_url(%{build_system: :cargo}), do: "#{@docs}/test-code-coverage/rust"
  def coverage_docs_url(_project), do: "#{@docs}/test-code-coverage"

  def badge_color("auto"), do: "information"
  def badge_color("all_record"), do: "warning"
  def badge_color(_), do: "neutral"

  @doc """
  The rule that decides `branch`, its position, and whether the branch is long-lived.
  """
  def evaluate(branch, rules, long_lived, default_branch) do
    policy = %RunPolicy{
      long_lived_branches: long_lived,
      rules: Enum.map(rules, &struct(RunPolicy.Rule, Map.take(&1, [:branches, :mode])))
    }

    %{position: position, long_lived: long_lived?} = RunPolicy.match(policy, branch, default_branch)
    %{rule: Enum.at(rules, position - 1), position: position, long_lived: long_lived?}
  end
end
