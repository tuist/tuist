defmodule Tuist.Tests.Coverage.Gates do
  @moduledoc """
  Coverage gates: a project's coverage rules (`Gates.Rule`), evaluated on a
  pull request's commit and reported as its `tuist/coverage` check run
  (`Gates.Workers.CheckRunWorker`) and in the pull request comment.

  A rule is over the project's total or over one module, at most one each. A
  module's is judged only when the pull request touches the module, and a
  module without a rule never is. A module is touched when it compiles a
  changed file or, when the pull request changes test files, when its coverage
  moved: test targets don't name the modules they test, and a pull request that
  only deletes tests must still be gated.

  A rule checks up to three figures, each with a warning and a failing
  threshold that can be off:

  - **total minimum**, and **total drop** (percentage points lost from the
    base), of the project or the module;
  - **patch minimum**, over the lines the pull request changes there, skipped
    when it changes fewer executable lines than `patch_minimum_lines`.

  A rule that can't be decided is `:unknown`, never failed. The totals
  need a complete commit, and the drop a complete base or ancestor. The patch
  is also judged on an incomplete commit: what is missing there can only cover
  more of the measured lines, so a patch that meets a threshold meets it for
  certain, and one below it counts only when the gap can't reach the changed
  files (`patch_exact?/3`).

  A changed source file no run compiled, nor an earlier push's, has lines
  nothing counted. When the commit's runs skipped tests that may be why, so a
  patch that isn't already below a threshold is unknown then, and so is
  whether a module is untouched.
  """
  import Ecto.Query

  alias Tuist.Accounts
  alias Tuist.Accounts.Account
  alias Tuist.Bundles.BundleSizeApprover
  alias Tuist.FeatureFlags
  alias Tuist.GitHistory
  alias Tuist.Projects.Project
  alias Tuist.Projects.VCSConnection
  alias Tuist.Repo
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.Coverage.Commits
  alias Tuist.Tests.Coverage.Gates.Approver
  alias Tuist.Tests.Coverage.Gates.Check
  alias Tuist.Tests.Coverage.Gates.Policy
  alias Tuist.Tests.Coverage.Gates.Rule
  alias Tuist.Tests.Coverage.Gates.Workers.CheckRunWorker
  alias Tuist.Tests.Coverage.Instrumentation
  alias Tuist.Tests.Coverage.Xcode
  alias Tuist.VCS

  @check_name "tuist/coverage"

  @doc "Whether the project can have a gate: it reports coverage, and its account has the feature flag."
  def available?(%Project{} = project),
    do: Coverage.supported?(project) and FeatureFlags.coverage_gates_enabled?(%Account{id: project.account_id})

  @doc "The project's gate, off when it never configured it."
  def policy(%Project{id: project_id}), do: Repo.get(Policy, project_id) || %Policy{project_id: project_id}

  def update_policy(%Project{} = project, attrs) do
    project |> policy() |> Policy.changeset(attrs) |> Repo.insert_or_update()
  end

  @doc "The project's rules, the one over its total first and then by module."
  def list_rules(%Project{id: project_id}),
    do: Repo.all(from(r in Rule, where: r.project_id == ^project_id, order_by: r.module))

  def create_rule(%Project{id: project_id}, attrs),
    do: %Rule{project_id: project_id} |> Rule.changeset(attrs) |> Repo.insert()

  def update_rule(%Rule{} = rule, attrs), do: rule |> Rule.changeset(attrs) |> Repo.update()

  def delete_rule(%Rule{} = rule), do: Repo.delete(rule, allow_stale: true)

  @doc "The rules the project's pull requests are checked against: none while gates are unavailable to it (`available?/1`) or its gate is off."
  def active_rules(%Project{} = project) do
    if available?(project) and policy(project).enabled, do: list_rules(project), else: []
  end

  @doc "Whether the project's pull requests get a check: its gate is on, with a rule."
  def enabled?(%Project{} = project), do: active_rules(project) != []

  @doc """
  The name of the project's check run. Check runs of one name on one commit
  replace each other on GitHub, so when several projects of a repository have
  gates only the first to configure them reports as `tuist/coverage`, and the
  others name themselves. The first keeps its name when others join, since a
  repository's branch protection refers to it.
  """
  def check_name(%Project{} = project) do
    first =
      Repo.one(
        from(own in VCSConnection,
          join: c in VCSConnection,
          on:
            c.provider == own.provider and
              fragment("lower(?) = lower(?)", c.repository_full_handle, own.repository_full_handle) and
              c.github_app_installation_id == own.github_app_installation_id,
          join: p in Policy,
          on: p.project_id == c.project_id,
          where: own.project_id == ^project.id,
          order_by: [asc: p.inserted_at, asc: p.project_id],
          limit: 1,
          select: p.project_id
        )
      )

    if first in [nil, project.id], do: @check_name, else: "#{@check_name} (#{project.name})"
  end

  @doc "Queues the check of a pull request's commit whose coverage was just folded complete."
  def enqueue(%Project{} = project, %{complete: true, pull_request_number: number, git_commit_sha: sha}) when number > 0,
    do: insert_job(project, sha)

  def enqueue(_project, _summary), do: :skipped

  @doc """
  Queues the check of a commit whose pipeline signalled completion with no
  coverage to report, so a required check never blocks its pull request.
  """
  def enqueue_unmeasured(%Project{} = project, sha), do: insert_job(project, sha)

  defp insert_job(project, sha) do
    if enabled?(project),
      do: %{project_id: project.id, git_commit_sha: sha} |> CheckRunWorker.new() |> Oban.insert(),
      else: :skipped
  end

  # Evaluation

  @doc """
  The rules over a commit's `Comparison.compare/3`, as a list of `%{rule:,
  module:, status:, coverage:, threshold:, reason:}`, one per figure judged:
  `rule` is the figure (`:module` for a module's whole rule that wasn't
  judged), `module` is nil for the project, `status` is `:pass`, `:warn`,
  `:fail`, `:skipped` or `:unknown`, `coverage` the figure's value (points for
  a drop) and `reason` why it was skipped or couldn't be decided.
  """
  def evaluate(%Project{} = project, rules, comparison) do
    {project_rules, module_rules} = Enum.split_with(rules, &(&1.module == ""))
    selective? = comparison.status == :incomplete or comparison.head.reported_kind != "measured"
    unmeasurable? = selective? and (module_rules != [] or Enum.any?(rules, &patch?/1))
    changes = if module_rules != [] or unmeasurable?, do: changed_paths(project, comparison)
    unmeasured? = unmeasurable? and Commits.unmeasured_among(project, comparison.head, changes.present) != []

    context = %{project: project, comparison: comparison, unmeasured?: unmeasured?}

    project_subject = %{
      module: nil,
      coverage: comparison.head.coverage,
      change: Map.get(comparison, :change),
      patch: comparison[:patch]
    }

    Enum.flat_map(project_rules, &rule_results(&1, project_subject, context)) ++
      module_results(module_rules, changes, context)
  end

  defp module_results([], _changes, _context), do: []

  defp module_results(rules, changes, %{project: project, comparison: comparison} = context) do
    {touched, known?} = touched_modules(project, comparison, changes)
    known? = known? and not context.unmeasured?
    targets = Map.new(comparison[:targets] || [], &{&1.name, &1})
    names = targets |> Map.keys() |> Enum.concat(touched) |> Enum.uniq()

    rules
    |> rule_modules(names)
    |> Enum.flat_map(fn {rule, module} ->
      cond do
        comparison.status == :complete and not is_map_key(targets, module) ->
          [result(:module, module, :skipped, reason: :unknown_module)]

        MapSet.member?(touched, module) ->
          rule_results(rule, module_subject(module, targets[module], comparison.patch), context)

        known? ->
          [result(:module, module, :skipped, reason: :untouched)]

        true ->
          [result(:module, module, :unknown, reason: :unknown_changes)]
      end
    end)
  end

  # Rules name modules in any case, and results as the commit reports them.
  # Xcode's coverage calls a target by its product's file, such as
  # `Core.framework`, which a rule may leave the extension out of.
  defp rule_modules(rules, names) do
    exact = Enum.group_by(names, &String.downcase/1)
    by_product = Enum.group_by(names, &(&1 |> Xcode.product_name() |> String.downcase()))

    for rule <- rules,
        key = String.downcase(rule.module),
        module <- exact[key] || by_product[key] || [rule.module],
        do: {rule, module}
  end

  defp module_subject(module, target, patch) do
    # A module missing from the patch has no executable line changed.
    figures = patch && Enum.find(patch.targets, %{executable_lines: 0, coverage: nil}, &(&1.name == module))

    %{
      module: module,
      coverage: target && target.coverage,
      change: target && target.change,
      patch: patch && Map.merge(figures, %{targets: [%{name: module}], truncated: patch.truncated})
    }
  end

  defp rule_results(rule, subject, context),
    do: total_results(rule, subject, context.comparison) ++ patch_results(rule, subject, context)

  defp total_results(rule, subject, %{status: :complete} = comparison),
    do: minimum_result(rule, subject) ++ drop_result(rule, subject, comparison.base)

  defp total_results(rule, subject, _comparison) do
    for {figure, true} <- [total_minimum: minimum?(rule), total_drop: drop?(rule)],
        do: result(figure, subject.module, :unknown, reason: :incomplete)
  end

  defp minimum?(rule), do: on?(rule.total_minimum_warn, rule.total_minimum_fail)
  defp drop?(rule), do: on?(rule.total_drop_warn, rule.total_drop_fail)
  defp patch?(rule), do: on?(rule.patch_minimum_warn, rule.patch_minimum_fail)
  defp on?(warn, fail), do: not is_nil(warn) or not is_nil(fail)

  defp minimum_result(rule, subject) do
    if minimum?(rule) do
      {status, threshold} =
        level(rule.total_minimum_warn, rule.total_minimum_fail, &(subject.coverage < &1))

      [result(:total_minimum, subject.module, status, coverage: subject.coverage, threshold: threshold)]
    else
      []
    end
  end

  defp drop_result(rule, subject, base) do
    cond do
      not drop?(rule) ->
        []

      is_nil(base) ->
        [result(:total_drop, subject.module, :unknown, reason: :no_base)]

      # A module the base didn't have can't have dropped.
      is_nil(subject.change) ->
        [result(:total_drop, subject.module, :skipped, reason: :new_module)]

      true ->
        {status, threshold} = level(rule.total_drop_warn, rule.total_drop_fail, &(-subject.change > &1))
        [result(:total_drop, subject.module, status, coverage: subject.change, threshold: threshold)]
    end
  end

  defp level(warn, fail, violated?) do
    cond do
      fail && violated?.(fail) -> {:fail, fail}
      warn && violated?.(warn) -> {:warn, warn}
      true -> {:pass, fail || warn}
    end
  end

  defp patch_results(rule, subject, context), do: if(patch?(rule), do: [patch_result(rule, subject, context)], else: [])

  defp patch_result(rule, %{module: module, patch: patch} = subject, %{comparison: comparison} = context) do
    unknown = &result(:patch_minimum, module, :unknown, reason: &1)

    cond do
      is_nil(comparison.requested_base_sha) -> unknown.(:no_base)
      is_nil(patch) -> unknown.(:no_diff)
      patch.truncated -> unknown.(:truncated)
      true -> rule |> measured_patch_result(subject, context) |> unless_unmeasured(context)
    end
  end

  # A figure below a threshold stands: the uncounted lines ran in no test.
  defp unless_unmeasured(%{status: status} = result, %{unmeasured?: true}) when status in [:pass, :skipped, :unknown],
    do: %{result | status: :unknown, coverage: nil, threshold: nil, reason: :unmeasured_files}

  defp unless_unmeasured(result, _context), do: result

  defp measured_patch_result(rule, %{module: module, patch: patch}, %{project: project, comparison: comparison}) do
    cond do
      patch.executable_lines == 0 ->
        result(:patch_minimum, module, :skipped, reason: :no_executable_lines)

      patch.executable_lines < rule.patch_minimum_lines ->
        result(:patch_minimum, module, :skipped, coverage: patch.coverage, reason: :small_change)

      true ->
        {status, threshold} = level(rule.patch_minimum_warn, rule.patch_minimum_fail, &(patch.coverage < &1))

        if comparison.status == :incomplete and status != :pass and not patch_exact?(project, comparison.head, patch),
          do: result(:patch_minimum, module, :unknown, reason: :incomplete),
          else: result(:patch_minimum, module, status, coverage: patch.coverage, threshold: threshold)
    end
  end

  # Gaps that leave out no test that ran a changed line: files no run
  # compiled, which `evaluate/3` rules out among the changed ones,
  # and prebuilt code without counters, as long as it isn't a changed module.
  # Every other reason is a test whose coverage is missing, which may have
  # executed the changed lines.
  @harmless_gaps [:unbuilt_file_changed, :unbuilt_file_unknown, :uninstrumented_code]

  defp patch_exact?(project, head, patch) do
    case Commits.gap_reasons(head) do
      [] ->
        false

      reasons ->
        reasons -- @harmless_gaps == [] and
          (:uninstrumented_code not in reasons or not uninstrumented_patch?(project, head, patch))
    end
  end

  defp uninstrumented_patch?(project, head, patch) do
    uninstrumented =
      project.id
      |> Instrumentation.incomplete_targets(Commits.runs(project.id, head.git_commit_sha))
      |> Map.values()
      |> List.flatten()

    Enum.any?(patch.targets, &(&1.name in uninstrumented))
  end

  # The names of the modules the pull request touches, and whether that is all
  # of them: with part of the changed files unknown, a module that breaks a
  # rule could be one of those left out.
  defp touched_modules(project, comparison, %{present: present, removed: removed, known?: known?}) do
    tests? = Enum.any?(present ++ removed, &test_path?/1)
    {base_modules, base_known?} = touched_from_base(project, comparison, removed, tests?)

    {project |> modules_of(comparison.head.git_commit_sha, present) |> MapSet.union(base_modules), known? and base_known?}
  end

  # What a removed file was in and, when tests changed, what moved. Both take
  # a complete commit with a base to tell.
  defp touched_from_base(project, %{status: :complete, base: %{} = base, targets: targets}, removed, tests?) do
    moved = for %{change: change, name: name} <- targets, tests?, change not in [nil, 0.0], into: MapSet.new(), do: name
    {MapSet.union(modules_of(project, base.git_commit_sha, removed), moved), true}
  end

  defp touched_from_base(_project, _comparison, removed, tests?), do: {MapSet.new(), not tests? and removed == []}

  defp modules_of(_project, _sha, []), do: MapSet.new()

  defp modules_of(project, sha, paths) do
    paths = MapSet.new(paths)

    for file <- Commits.final_files(project.id, sha),
        MapSet.member?(paths, file.path),
        target <- file.targets,
        into: MapSet.new(),
        do: target
  end

  # Not every client reports its test files, so they are told by their path.
  defp test_path?(path), do: String.match?(path, ~r/test|spec/i)

  # The paths the pull request changed: from the stored listings, else the diff.
  defp changed_paths(_project, %{requested_base_sha: nil}), do: %{present: [], removed: [], known?: false}

  defp changed_paths(project, %{head: head, requested_base_sha: base_sha}) do
    stored =
      if head.git_repository_id in [nil, 0],
        do: :unknown,
        else: GitHistory.changed_files(head.git_repository_id, base_sha, head.git_commit_sha)

    with :unknown <- stored,
         {:ok, diff} <- VCS.changed_lines(project, base_sha, head.git_commit_sha) do
      %{present: Enum.map(diff.files, & &1.path), removed: diff.removed_paths, known?: not diff.truncated}
    else
      files when is_list(files) ->
        {removed, present} = Enum.split_with(files, &is_nil(&1.to))
        %{present: Enum.map(present, & &1.path), removed: Enum.map(removed, & &1.path), known?: true}

      _error ->
        %{present: [], removed: [], known?: false}
    end
  end

  defp result(rule, module, status, fields) do
    Map.merge(
      %{rule: rule, module: module, status: status, coverage: nil, threshold: nil, reason: nil},
      Map.new(fields)
    )
  end

  # Reporting

  @doc """
  The results' overall status: the worst one, where one that couldn't be
  decided ranks below a warning, and `:skipped` when none was judged.
  """
  def status(results) do
    statuses = Enum.map(results, & &1.status)
    Enum.find([:fail, :warn, :unknown, :pass], :skipped, &(&1 in statuses))
  end

  @doc "The results as a Markdown table, worst first, at most `:limit` rows."
  def table(results, opts \\ []) do
    limit = Keyword.get(opts, :limit, 50)
    order = %{fail: 0, warn: 1, unknown: 2, pass: 3, skipped: 4}
    sorted = Enum.sort_by(results, &{order[&1.status], not is_nil(&1.module)})
    more = length(sorted) - limit
    rows = sorted |> Enum.take(limit) |> Enum.map_join("\n", &row/1)

    "| | Rule | Applies to | Result |\n| - | - | - | - |\n#{rows}" <>
      if(more > 0, do: "\n\n#{more} more not shown.", else: "")
  end

  defp row(result) do
    module = result.module && "`#{String.replace(result.module, ["|", "`"], "")}`"

    subject =
      case {result.rule, module} do
        {:patch_minimum, nil} -> "Changed lines"
        {:patch_minimum, module} -> "Changed lines in #{module}"
        {_figure, nil} -> "Project"
        {_figure, module} -> module
      end

    "| #{icon(result.status)} | #{rule_label(result.rule)} | #{subject} | #{describe(result)} |"
  end

  defp icon(:fail), do: "❌"
  defp icon(:warn), do: "⚠️"
  defp icon(:pass), do: "✅"
  defp icon(_status), do: "➖"

  defp rule_label(:total_minimum), do: "Minimum coverage"
  defp rule_label(:total_drop), do: "Coverage drop"
  defp rule_label(:patch_minimum), do: "Minimum patch coverage"
  defp rule_label(:module), do: "Module rule"

  defp describe(%{reason: :incomplete}), do: "Not checked: the commit's coverage is incomplete"
  defp describe(%{reason: :no_base}), do: "Not checked: no base commit with complete coverage"
  defp describe(%{reason: :unknown_changes}), do: "Not checked: the changed files aren't all known"
  defp describe(%{reason: :untouched}), do: "Skipped: the pull request doesn't touch this module"
  defp describe(%{reason: :unknown_module}), do: "Skipped: the commit has no coverage for a module with this name"
  defp describe(%{reason: :new_module}), do: "Skipped: the base has no coverage for this module"
  defp describe(%{reason: :no_diff}), do: "Not checked: the diff couldn't be read"
  defp describe(%{reason: :truncated}), do: "Not checked: GitHub listed only part of the diff"

  defp describe(%{reason: :unmeasured_files}), do: "Not checked: no test run compiled some of the changed files"

  defp describe(%{reason: :no_executable_lines}), do: "Skipped: no changed line is executable code"
  defp describe(%{reason: :small_change}), do: "Skipped: the change is under the minimum size"

  defp describe(%{rule: :total_drop, status: :pass, coverage: change}), do: "#{signed(change)} points"

  defp describe(%{rule: :total_drop, coverage: change, threshold: threshold}),
    do: "#{signed(change)} points, more than the #{threshold} allowed"

  defp describe(%{status: :pass, coverage: coverage}), do: "#{coverage}%"
  defp describe(%{coverage: coverage, threshold: threshold}), do: "#{coverage}%, below #{threshold}%"

  defp signed(change) when change > 0, do: "+#{change}"
  defp signed(change), do: "#{change}"

  # Checks and acceptance

  def get_check(%Project{id: project_id}, head_sha), do: Repo.get_by(Check, project_id: project_id, head_sha: head_sha)

  @doc "Who accepted the check that reports the measured commit, or nil."
  def accepted_by(%Project{id: project_id}, measured_sha) do
    Repo.one(
      from(c in Check,
        where: c.project_id == ^project_id and c.measured_sha == ^measured_sha and not is_nil(c.accepted_at),
        limit: 1,
        select: c.accepted_by_handle
      )
    )
  end

  def get_check_by_id(id) do
    case Ecto.UUID.cast(id) do
      {:ok, id} -> Check |> Repo.get(id) |> Repo.preload(project: [vcs_connection: :github_app_installation])
      :error -> nil
    end
  end

  @doc """
  The head commit's check, created on first use. Another commit measured for
  the same head (a merge checkout made again) takes the check over, keeping
  its acceptance, only until a rule was decided on it. A decided result then
  changes only with the commit it was decided on, so no other commit can
  clear a failure.
  """
  def ensure_check(%Project{id: project_id} = project, head_sha, measured_sha) do
    take_over =
      from(c in Check,
        where: is_nil(c.evaluated_at) or c.measured_sha == ^measured_sha,
        update: [set: [measured_sha: ^measured_sha, updated_at: ^DateTime.utc_now(:second)]]
      )

    %Check{}
    |> Check.changeset(%{project_id: project_id, head_sha: head_sha, measured_sha: measured_sha})
    |> Repo.insert!(on_conflict: take_over, conflict_target: [:project_id, :head_sha], allow_stale: true)

    case get_check(project, head_sha) do
      %Check{measured_sha: ^measured_sha} = check -> {:ok, check}
      _ -> {:error, :decided}
    end
  end

  @doc "Drops the checks last updated before `cutoff`."
  def prune_checks(cutoff), do: Repo.delete_all(from(c in Check, where: c.updated_at < ^cutoff))

  def update_check(%Check{} = check, attrs), do: check |> Check.changeset(attrs) |> Repo.update!()

  @doc """
  Whether the GitHub user who pressed Accept may override the project's
  failed check. GitHub offers the button only to people with write access,
  which is all `:everyone` asks; `:selected` also matches the approvers on
  GitHub's numeric id.
  """
  def authorize_acceptance(%Project{} = project, sender) do
    case {policy(project).approval_policy, sender} do
      {:everyone, _sender} ->
        :ok

      {:selected, %{id: github_id}} when is_binary(github_id) and github_id != "" ->
        approvers = from(a in Approver, where: a.project_id == ^project.id and a.github_id == ^github_id)
        if Repo.exists?(approvers), do: :ok, else: {:error, :not_an_approver}

      _ ->
        {:error, :not_an_approver}
    end
  end

  @doc """
  Records the acceptance and queues the check's update. `user_github_id` is
  the presser's id on github.com, nil for one from another GitHub host.
  """
  def accept(%Check{} = check, %{handle: handle, user_github_id: user_github_id}) do
    identity = user_github_id && Accounts.get_oauth2_identity_by_provider_and_id(:github, user_github_id)

    check =
      update_check(check, %{
        accepted_at: DateTime.utc_now(),
        accepted_by_handle: handle,
        accepted_by_user_id: identity && identity.user_id
      })

    %{project_id: check.project_id, git_commit_sha: check.measured_sha} |> CheckRunWorker.new() |> Oban.insert!()
    project = Repo.get!(Project, check.project_id)
    VCS.enqueue_coverage_pull_request_comment(project, Commits.summary(project.id, check.measured_sha))
    {:ok, check}
  end

  def list_approvers(%Project{id: project_id}),
    do: Repo.all(from(a in Approver, where: a.project_id == ^project_id, order_by: a.github_handle))

  @doc "Adds an approver by GitHub username, resolved to the account's numeric id."
  def add_approver(%Project{} = project, handle) do
    handle = handle |> String.trim() |> String.trim_leading("@") |> String.downcase()

    if BundleSizeApprover.valid_handle?(handle) do
      case VCS.get_user_by_username(%{username: handle, project: project}) do
        {:ok, %VCS.User{id: github_id, username: username}} when is_binary(github_id) ->
          %Approver{}
          |> Approver.changeset(%{project_id: project.id, github_handle: username, github_id: github_id})
          |> Repo.insert()

        {:error, :no_vcs_connection} = error ->
          error

        {:error, :not_found} ->
          {:error, :github_user_not_found}

        _ ->
          {:error, :github_unavailable}
      end
    else
      {:error, :invalid_github_handle}
    end
  end

  def delete_approver(%Project{id: project_id}, id) do
    with {:ok, id} <- Ecto.UUID.cast(id),
         do: Repo.delete_all(from(a in Approver, where: a.project_id == ^project_id and a.id == ^id))

    :ok
  end
end
