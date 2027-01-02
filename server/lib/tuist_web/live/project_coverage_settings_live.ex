defmodule TuistWeb.ProjectCoverageSettingsLive do
  @moduledoc """
  The project's coverage gate (`Tuist.Tests.Coverage.Gates`): whether it is
  on, the rules its pull requests are checked against, one over the project and
  one per module, and who may accept a failed check. The rules and approvals
  only show while the gate is on, so none is saved that looks active and isn't.
  """
  use TuistWeb, :live_view
  use Noora

  import TuistWeb.Components.GitHubNotices

  alias Tuist.Authorization
  alias Tuist.Projects
  alias Tuist.Repo
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Gates
  alias Tuist.Tests.Coverage.Gates.Rule
  alias Tuist.VCS
  alias TuistWeb.Helpers.OpenGraph

  require Logger

  @fields [:module, :patch_minimum_lines | Rule.thresholds()]

  @impl true
  def mount(_params, _uri, %{assigns: %{selected_project: project, current_user: current_user}} = socket) do
    if not Coverage.supported?(project),
      do: raise(TuistWeb.Errors.NotFoundError, dgettext("dashboard_projects", "Page not found."))

    if Authorization.authorize(:project_update, current_user, project) != :ok do
      raise TuistWeb.Errors.UnauthorizedError,
            dgettext("dashboard_projects", "You are not authorized to perform this action.")
    end

    policy = Gates.policy(project)
    connected = Repo.preload(project, vcs_connection: :github_app_installation)

    {:ok,
     socket
     |> assign(:head_title, "#{dgettext("dashboard_projects", "Code coverage")} · #{project.name} · Tuist")
     |> assign(
       OpenGraph.project_image_assigns(project,
         title: dgettext("dashboard_projects", "Code coverage"),
         subtitle: dgettext("dashboard_projects", "Project settings")
       )
     )
     |> assign(:has_vcs_connection, Projects.has_vcs_connection?(connected))
     |> assign(:vcs_connection, connected.vcs_connection)
     |> assign_async(:contents_refused, fn -> {:ok, %{contents_refused: VCS.contents_refused?(connected)}} end)
     |> assign(:check_name, Gates.check_name(project))
     |> assign(:approval_policy, policy.approval_policy)
     |> assign(:approvers, Gates.list_approvers(project))
     |> assign(approver_handle: "", approver_error: nil)
     |> assign(:enabled, policy.enabled)
     |> assign(:rules, Gates.list_rules(project))
     |> assign_rule_form(%Rule{}, :project)}
  end

  @impl true
  def handle_params(_params, _uri, socket), do: {:noreply, socket}

  @impl true
  def handle_event("toggle_gate", %{"checked" => checked}, %{assigns: %{selected_project: project}} = socket)
      when is_boolean(checked) do
    {:ok, policy} = Gates.update_policy(project, %{enabled: checked})
    log_change(socket, "gate turned #{if policy.enabled, do: "on", else: "off"}")
    {:noreply, assign(socket, enabled: policy.enabled, check_name: Gates.check_name(project))}
  end

  def handle_event("open_rule_modal", %{"id" => id}, socket) do
    case find_rule(socket, id) do
      nil -> {:noreply, socket}
      rule -> {:noreply, assign_rule_form(socket, rule, rule_target(rule))}
    end
  end

  # A new rule starts over the project until that one exists.
  def handle_event("open_rule_modal", _params, socket) do
    target = if Enum.any?(socket.assigns.rules, &(&1.module == "")), do: :module, else: :project
    {:noreply, assign_rule_form(socket, %Rule{}, target)}
  end

  def handle_event("close_rule_modal", _params, socket), do: {:noreply, close_rule_modal(socket)}

  def handle_event("select_rule_target", %{"target" => target}, socket) when target in ["project", "module"] do
    {:noreply, assign(socket, rule_target: String.to_existing_atom(target), rule_errors: %{})}
  end

  def handle_event("change_rule", params, socket) do
    form = Map.merge(socket.assigns.rule_form, Map.take(params, Map.keys(socket.assigns.rule_form)))
    {:noreply, assign(socket, rule_form: form, rule_errors: %{})}
  end

  def handle_event("save_rule", params, %{assigns: %{selected_project: project}} = socket) do
    form = Map.merge(socket.assigns.rule_form, Map.take(params, Map.keys(socket.assigns.rule_form)))
    attrs = Map.new(form, fn {field, value} -> {field, normalize(field, value)} end)
    attrs = if socket.assigns.rule_target == :project, do: %{attrs | "module" => ""}, else: attrs

    with :ok <- validate_target(socket.assigns.rule_target, attrs),
         {:ok, rule} <- write_rule(project, socket.assigns.edited_rule, attrs) do
      log_change(socket, "rule set to #{rule_text(rule)} (was #{rule_text(socket.assigns.edited_rule)})")
      {:noreply, socket |> assign(:rules, Gates.list_rules(project)) |> close_rule_modal()}
    else
      {:error, errors} -> {:noreply, assign(socket, rule_form: form, rule_errors: error_messages(errors, socket))}
    end
  end

  def handle_event("delete_rule", %{"id" => id}, %{assigns: %{selected_project: project}} = socket) do
    if rule = find_rule(socket, id) do
      {:ok, _rule} = Gates.delete_rule(rule)
      log_change(socket, "rule #{rule_text(rule)} deleted")
    end

    {:noreply, assign(socket, :rules, Gates.list_rules(project))}
  end

  def handle_event("select_approval_policy", %{"policy" => policy}, %{assigns: %{selected_project: project}} = socket)
      when policy in ["everyone", "selected"] do
    {:ok, policy} = Gates.update_policy(project, %{approval_policy: policy})
    log_change(socket, "approval policy set to #{policy.approval_policy}")
    {:noreply, assign(socket, :approval_policy, policy.approval_policy)}
  end

  def handle_event("open_add_approver_modal", _params, socket) do
    {:noreply, assign(socket, approver_handle: "", approver_error: nil)}
  end

  def handle_event("close_add_approver_modal", _params, socket) do
    {:noreply, close_approver_modal(socket)}
  end

  def handle_event("update_approver_handle", %{"value" => handle}, socket) do
    {:noreply, assign(socket, approver_handle: handle, approver_error: nil)}
  end

  def handle_event("add_approver", _params, %{assigns: %{selected_project: project}} = socket) do
    case Gates.add_approver(project, socket.assigns.approver_handle) do
      {:ok, approver} ->
        log_change(socket, "approver #{approver.github_handle} (GitHub id #{approver.github_id}) added")
        {:noreply, socket |> assign(:approvers, Gates.list_approvers(project)) |> close_approver_modal()}

      # Keeps the modal open so the message lands next to the field it is about.
      {:error, reason} ->
        {:noreply, assign(socket, :approver_error, approver_error(reason))}
    end
  end

  def handle_event("delete_approver", %{"id" => id}, %{assigns: %{selected_project: project}} = socket) do
    approver = Enum.find(socket.assigns.approvers, &(&1.id == id))
    :ok = Gates.delete_approver(project, id)

    if approver do
      log_change(socket, "approver #{approver.github_handle} (GitHub id #{approver.github_id}) removed")
    end

    {:noreply, assign(socket, :approvers, Gates.list_approvers(project))}
  end

  # The gate decides what may merge, so who changed it is recorded.
  defp log_change(%{assigns: %{selected_project: project, current_user: user}}, change),
    do: Logger.info("coverage gates: #{change} in project #{project.id} by user #{user.id}")

  defp rule_text(%Rule{id: nil}), do: "none"
  defp rule_text(rule), do: inspect(Map.take(rule, @fields))

  defp close_approver_modal(socket) do
    socket
    |> assign(approver_handle: "", approver_error: nil)
    |> push_event("close-modal", %{id: "add-approver-modal"})
  end

  # Rules come from the project's own list, so an id of another project's finds none.
  defp find_rule(socket, id), do: Enum.find(socket.assigns.rules, &(&1.id == id))

  defp rule_target(%Rule{module: ""}), do: :project
  defp rule_target(%Rule{}), do: :module

  defp write_rule(project, %Rule{id: nil}, attrs), do: Gates.create_rule(project, attrs)
  defp write_rule(_project, rule, attrs), do: Gates.update_rule(rule, attrs)

  defp validate_target(:module, attrs) do
    if attrs["module"] == "", do: {:error, %{errors: [module: {"can't be blank", [validation: :required]}]}}, else: :ok
  end

  defp validate_target(:project, _attrs), do: :ok

  defp assign_rule_form(socket, rule, target) do
    form = Map.new(@fields, &{to_string(&1), rule |> Map.fetch!(&1) |> format()})
    assign(socket, edited_rule: rule, rule_target: target, rule_form: form, rule_errors: %{})
  end

  defp close_rule_modal(socket) do
    id = rule_modal_id(socket.assigns.edited_rule)
    socket |> assign_rule_form(%Rule{}, :project) |> push_event("close-modal", %{id: id})
  end

  defp rule_modal_id(%Rule{id: nil}), do: "create-coverage-rule-modal"
  defp rule_modal_id(%Rule{id: id}), do: "update-coverage-rule-modal-#{id}"

  # Whether the form is about this rule: every row has a dialog, one is open.
  defp editing?(edited, rule), do: edited.id == rule.id

  defp format(nil), do: ""
  defp format(value) when is_float(value) and trunc(value) == value, do: value |> trunc() |> to_string()
  defp format(value), do: to_string(value)

  # A number typed with a percent sign or a decimal comma is still that number.
  defp normalize("module", value), do: String.trim(value)

  defp normalize(field, value) do
    case value |> String.trim() |> String.trim_trailing("%") |> String.trim() |> String.replace(",", ".") do
      "" when field == "patch_minimum_lines" -> "0"
      value -> value
    end
  end

  defp error_messages(%{errors: errors}, socket) do
    Map.new(errors, fn {field, error} -> {field, error_message(field, error, socket.assigns.rule_target)} end)
  end

  defp error_message(:module, {_message, opts}, target) do
    cond do
      opts[:validation] == :required -> dgettext("dashboard_projects", "Enter the module's name.")
      opts[:validation] == :length -> dgettext("dashboard_projects", "Enter a shorter name.")
      target == :project -> dgettext("dashboard_projects", "The project already has a rule. Edit it instead.")
      true -> dgettext("dashboard_projects", "This module already has a rule. Edit it instead.")
    end
  end

  defp error_message(:thresholds, _error, _target), do: dgettext("dashboard_projects", "Set at least one value.")

  defp error_message(:patch_minimum_lines, _error, _target),
    do: dgettext("dashboard_projects", "Enter a whole number of lines.")

  defp error_message(field, {_message, opts}, _target) do
    cond do
      opts[:validation] in [:cast, :number] ->
        dgettext("dashboard_projects", "Enter a number from 0 to 100.")

      field == :total_drop_warn ->
        dgettext("dashboard_projects", "Must be at or below the failing value.")

      true ->
        dgettext("dashboard_projects", "Must be at or above the failing value.")
    end
  end

  attr :rule, Rule, required: true
  attr :edited_rule, Rule, required: true
  attr :form, :map, required: true
  attr :errors, :map, required: true
  attr :target, :atom, required: true
  slot :trigger, required: true

  # The dialog that adds a rule, or edits one in its row.
  defp rule_modal(assigns) do
    assigns = assign(assigns, id: rule_modal_id(assigns.rule), open: editing?(assigns.edited_rule, assigns.rule))

    ~H"""
    <.modal
      id={@id}
      data-threshold-modal
      title={
        if @rule.id,
          do: dgettext("dashboard_projects", "Update coverage rule"),
          else: dgettext("dashboard_projects", "Create coverage rule")
      }
      header_size="large"
      on_dismiss="close_rule_modal"
    >
      <:trigger :let={attrs}>{render_slot(@trigger, attrs)}</:trigger>
      <.content_divider />
      <form
        :if={@open}
        id={"#{@id}-form"}
        data-part="alert-form"
        phx-change="change_rule"
        phx-submit="save_rule"
        novalidate
      >
        <div data-part="schedule-row">
          <label data-part="schedule-label">{dgettext("dashboard_projects", "Applies to")}</label>
          <.dropdown id={"#{@id}-target"} label={target_label(@target)}>
            <.menu_item
              :for={target <- [:project, :module]}
              value={Atom.to_string(target)}
              label={target_label(target)}
              phx-click="select_rule_target"
              phx-value-target={target}
              selected={@target == target}
            />
          </.dropdown>
        </div>
        <div :if={@target == :module} data-part="schedule-row">
          <label data-part="schedule-label" for={"#{@id}-module"}>
            {dgettext("dashboard_projects", "Module")}
          </label>
          <.text_input
            type="basic"
            id={"#{@id}-module"}
            name="module"
            value={@form["module"]}
            placeholder={dgettext("dashboard_projects", "Name as shown in Code Coverage")}
            autocomplete="off"
            error={@errors[:module]}
          />
        </div>
        <.hint_text
          :if={@target == :project and @errors[:module]}
          label={@errors[:module]}
          variant="destructive"
        />
        <div :for={check <- checks(@target)} data-part="rule">
          <div data-part="rule-text">
            <span data-part="rule-title">{check.title}</span>
            <span data-part="rule-description">{check.description}</span>
          </div>
          <div data-part="rule-fields">
            <div :for={field <- check.fields} data-part="rule-field">
              <.text_input
                type="basic"
                id={"#{@id}-#{field.name}"}
                name={field.name}
                label={field.label}
                value={@form[to_string(field.name)]}
                placeholder={field.placeholder}
                inputmode="decimal"
                error={@errors[field.name]}
              />
            </div>
          </div>
        </div>
        <.hint_text :if={@errors[:thresholds]} label={@errors[:thresholds]} variant="destructive" />
      </form>
      <.content_divider />
      <:footer>
        <.modal_footer>
          <:action>
            <.button
              type="button"
              label={dgettext("dashboard_projects", "Cancel")}
              variant="secondary"
              phx-click="close_rule_modal"
            />
          </:action>
          <:action>
            <.button
              type="submit"
              form={"#{@id}-form"}
              label={
                if @rule.id,
                  do: dgettext("dashboard_projects", "Save"),
                  else: dgettext("dashboard_projects", "Create")
              }
              variant="primary"
            />
          </:action>
        </.modal_footer>
      </:footer>
    </.modal>
    """
  end

  defp target_label(:project), do: dgettext("dashboard_projects", "The project")
  defp target_label(:module), do: dgettext("dashboard_projects", "A module")

  defp checks(target) do
    [
      %{
        title: dgettext("dashboard_projects", "Minimum coverage"),
        description:
          if(target == :project,
            do: dgettext("dashboard_projects", "The coverage of the whole project."),
            else: dgettext("dashboard_projects", "The module's coverage, when the pull request touches it.")
          ),
        fields: [
          %{name: :total_minimum_fail, label: dgettext("dashboard_projects", "Fail below (%)"), placeholder: off()},
          %{name: :total_minimum_warn, label: dgettext("dashboard_projects", "Warn below (%)"), placeholder: off()}
        ]
      },
      %{
        title: dgettext("dashboard_projects", "Coverage drop"),
        description: dgettext("dashboard_projects", "Percentage points lost from the base. 0 catches any drop."),
        fields: [
          %{name: :total_drop_fail, label: dgettext("dashboard_projects", "Fail above (points)"), placeholder: off()},
          %{name: :total_drop_warn, label: dgettext("dashboard_projects", "Warn above (points)"), placeholder: off()}
        ]
      },
      %{
        title: dgettext("dashboard_projects", "Minimum patch coverage"),
        description:
          dgettext(
            "dashboard_projects",
            "The coverage of the lines the pull request changes. Skipped under the minimum size."
          ),
        fields: [
          %{name: :patch_minimum_fail, label: dgettext("dashboard_projects", "Fail below (%)"), placeholder: off()},
          %{name: :patch_minimum_warn, label: dgettext("dashboard_projects", "Warn below (%)"), placeholder: off()},
          %{name: :patch_minimum_lines, label: dgettext("dashboard_projects", "Minimum size (lines)"), placeholder: "0"}
        ]
      }
    ]
  end

  defp levels_label(nil, nil, _unit), do: "—"

  defp levels_label(fail, warn, unit) do
    [
      fail && dgettext("dashboard_projects", "Fail %{value}", value: format(fail) <> unit),
      warn && dgettext("dashboard_projects", "Warn %{value}", value: format(warn) <> unit)
    ]
    |> Enum.filter(& &1)
    |> Enum.join(" · ")
  end

  defp off, do: dgettext("dashboard_projects", "Off")

  defp approval_policy_label(:everyone), do: dgettext("dashboard_projects", "Anyone")
  defp approval_policy_label(:selected), do: dgettext("dashboard_projects", "Selected GitHub users")

  defp approval_policy_description(:everyone),
    do: dgettext("dashboard_projects", "Anyone with write access to the repository.")

  defp approval_policy_description(:selected),
    do: dgettext("dashboard_projects", "Only the GitHub usernames you add below.")

  defp approver_error(:no_vcs_connection),
    do: dgettext("dashboard_projects", "Connect the project to a GitHub repository first.")

  defp approver_error(:github_user_not_found), do: dgettext("dashboard_projects", "No GitHub user has this username.")
  defp approver_error(:invalid_github_handle), do: dgettext("dashboard_projects", "Enter a valid GitHub username.")

  defp approver_error(:github_unavailable),
    do: dgettext("dashboard_projects", "GitHub couldn't be reached. Try again in a moment.")

  defp approver_error(%Ecto.Changeset{}), do: dgettext("dashboard_projects", "This user is already an approver.")
end
