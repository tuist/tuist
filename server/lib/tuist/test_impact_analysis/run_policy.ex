defmodule Tuist.TestImpactAnalysis.RunPolicy do
  @moduledoc """
  The run policy of coverage-based test selection: which tests a CI run
  runs and whether it records what each test executed, decided by the first
  branch rule that matches the run's branch. Each rule picks one `mode`:

  - `all`: every test runs, with run-level coverage (a merge queue).
  - `all_record`: every test runs, recording test-level evidence when it's
    needed (below), run-level coverage otherwise.
  - `select`: coverage-based selection, with run-level coverage.
  - `auto`: every test runs and records when evidence is needed; otherwise
    the run selects at run level.

  Evidence is needed when the scope has no baseline, a tracked file changed
  since it, more than #{10}% of the files its runs measured changed since
  it, no baseline of the scope recorded test-level evidence in the last
  #{24} hours, or one changed file was executed by more than #{25}% of the
  baseline's tests: every run until the next recording would select those
  tests again. Only files the baseline measured count, so commits to other
  projects of a monorepo don't. The fold stores on each baseline how many
  files its runs measured and whether they recorded, so a decision reads
  ClickHouse only for a diff large enough to cross the threshold, and reads
  each changed file's reach last. Only a run of every test refreshes evidence, so a
  selective run never records. These thresholds are Tuist's: they aren't
  configurable and can change.

  Patterns are globs where `**` crosses slashes and `*` and `?` stay within
  a segment, plus the tokens `{default_branch}` (the project's default
  branch) and `{long_lived_branches}` (any of the policy's long-lived
  branches). The last rule is always the catch-all, `["*"]`, which matches
  every branch.

  The policy applies only to Xcode, Gradle, Mix, Cargo and struo (`:once`)
  projects with the `:test_selection_run_policy` flag (`enabled?/1`); Bazel
  projects' runs decide as before.

  A project without a row of its own (`test_selection_policies`) uses the
  defaults: the default branch runs every test and records when evidence is
  needed (`all_record`), every other branch selects.
  """
  use Ecto.Schema

  import Ecto.Changeset
  import Ecto.Query

  alias Tuist.ClickHouseRepo
  alias Tuist.FeatureFlags
  alias Tuist.Projects.Project
  alias Tuist.Repo
  alias Tuist.TestImpactAnalysis.Baseline
  alias Tuist.TestImpactAnalysis.Storage
  alias Tuist.TestImpactAnalysis.TestEvidence
  alias Tuist.Tests.Coverage
  alias Tuist.Tests.CoverageRunFile

  @catch_all "*"
  @modes ~w(all all_record select auto)
  # The share of the baseline's measured files a run's diff may change, in
  # percent, before the scope needs fresh evidence.
  @max_changed_percent 10
  @max_recording_age_hours 24
  # The share of the baseline's tests one changed file may reach, in
  # percent, before the scope needs fresh evidence.
  @max_reach_percent 25
  @no_reach %{wide: false, reach_path: nil, reach_tests: 0, evidence_tests: 0}
  # Changed paths per numerator query: each chunk is one array parameter,
  # which ClickHouse caps at 128 KiB.
  @changed_chunk 1_000
  @max_rules 50
  @max_patterns 50
  @max_pattern_length 255

  @primary_key {:project_id, :id, autogenerate: false}
  schema "test_selection_policies" do
    field :long_lived_branches, {:array, :string}, default: []

    embeds_many :rules, Rule, primary_key: false, on_replace: :delete do
      field :branches, {:array, :string}
      field :mode, :string
    end

    timestamps(type: :utc_datetime)
  end

  def catch_all, do: @catch_all

  @doc """
  Whether the project's runs follow its run policy: behind the
  `:test_selection_run_policy` flag, and for every build system but Bazel.
  Bazel projects' runs decide as before and their responses carry no
  `coverage_scope`.
  """
  @build_systems [:xcode, :gradle, :mix, :cargo, :once]
  def enabled?(%Project{} = project),
    do: project.build_system in @build_systems and FeatureFlags.test_selection_run_policy_enabled?(project)

  def modes, do: @modes

  @doc "The policy of a project that never changed it."
  def defaults(project_id \\ nil) do
    %__MODULE__{
      project_id: project_id,
      long_lived_branches: ["{default_branch}"],
      rules: [
        %__MODULE__.Rule{branches: ["{default_branch}"], mode: "all_record"},
        %__MODULE__.Rule{branches: [@catch_all], mode: "select"}
      ]
    }
  end

  @doc "The project's policy, or the defaults when it never changed them."
  def get(%Project{id: project_id}) do
    Repo.get(__MODULE__, project_id) || defaults(project_id)
  end

  @doc """
  Replaces the project's policy with `attrs` (`long_lived_branches` and
  `rules`, each rule with `branches` and `mode`). Returns
  `{:ok, policy}` or `{:error, changeset}`.
  """
  def update(%Project{id: project_id}, attrs) do
    (Repo.get(__MODULE__, project_id) || %__MODULE__{project_id: project_id})
    |> changeset(attrs)
    |> Repo.insert_or_update()
  end

  @doc "Puts the project back on the defaults."
  def reset(%Project{id: project_id}) do
    Repo.delete_all(from(p in __MODULE__, where: p.project_id == ^project_id))
    :ok
  end

  def changeset(policy, attrs) do
    policy
    |> cast(attrs, [:long_lived_branches])
    |> cast_embed(:rules, required: true, with: &rule_changeset/2)
    |> update_change(:long_lived_branches, &(&1 |> Enum.map(fn b -> String.trim(b) end) |> Enum.uniq()))
    |> validate_required([:long_lived_branches])
    |> validate_length(:long_lived_branches, max: @max_patterns)
    |> validate_change(:long_lived_branches, &validate_patterns/2)
    |> validate_rules()
  end

  defp rule_changeset(rule, attrs) do
    rule
    |> cast(attrs, [:branches, :mode])
    |> validate_required([:branches, :mode])
    |> validate_inclusion(:mode, @modes)
    |> validate_length(:branches, min: 1, max: @max_patterns)
    |> validate_change(:branches, &validate_patterns/2)
  end

  defp validate_patterns(field, patterns) do
    context = if field == :long_lived_branches, do: :long_lived, else: :rule

    case Enum.find(patterns, &(pattern_error(&1, context) != nil)) do
      nil -> []
      pattern -> [{field, "#{inspect(pattern)} is not a branch name, glob or token: #{pattern_error(pattern, context)}"}]
    end
  end

  @doc """
  Why `pattern` can't be a branch pattern, or nil when it can. `context` is
  `:rule` for a rule's branches and `:long_lived` for the long-lived list,
  which can't name itself or match every branch. A pattern is a token
  (`{default_branch}`, and `{long_lived_branches}` in rules), the catch-all
  (`*`, in rules), or a glob that, with `*` and `?` taken as letters, is a
  branch name Git accepts (`git check-ref-format --branch`).
  """
  def pattern_error("{default_branch}", _context), do: nil
  def pattern_error("{long_lived_branches}", :rule), do: nil
  def pattern_error(@catch_all, :rule), do: nil

  def pattern_error(pattern, context) when is_binary(pattern) do
    name = String.replace(pattern, ["*", "?"], "x")

    cond do
      String.trim(pattern) == "" -> :empty
      byte_size(pattern) > @max_pattern_length -> :too_long
      String.contains?(pattern, ["{", "}"]) -> :unknown_token
      context == :long_lived and String.trim(pattern, "*") in ["", "/"] -> :too_broad
      not branch_name?(name) -> :not_a_branch
      true -> nil
    end
  end

  def pattern_error(_pattern, _context), do: :not_a_branch

  # Git's ref name rules (git-check-ref-format), for a branch.
  defp branch_name?(name) do
    components = String.split(name, "/")

    not String.match?(name, ~r/[\x00-\x20\x7f~^:\[\\]/) and
      not String.contains?(name, ["..", "@{", "//"]) and
      not String.starts_with?(name, ["/", "-"]) and
      not String.ends_with?(name, ["/", "."]) and
      name != "@" and
      not Enum.any?(components, &(String.starts_with?(&1, ".") or String.ends_with?(&1, ".lock")))
  end

  # Every branch has an answer: the last rule, and only it, is the catch-all.
  defp validate_rules(changeset) do
    rules = get_field(changeset, :rules) || []
    {others, last} = Enum.split(rules, -1)

    cond do
      length(rules) > @max_rules ->
        add_error(changeset, :rules, "must be at most #{@max_rules}")

      last == [] or hd(last).branches != [@catch_all] ->
        add_error(changeset, :rules, "must end with the catch-all rule")

      Enum.any?(others, &(@catch_all in &1.branches)) ->
        add_error(changeset, :rules, "can only use the catch-all in the last rule")

      true ->
        changeset
    end
  end

  @doc """
  The rule that decides `branch` and its position, counting from 1, and
  whether the branch is long-lived.
  """
  def match(%__MODULE__{} = policy, branch, default_branch) do
    {rule, position} =
      policy.rules
      |> Enum.with_index(1)
      |> Enum.find(fn {rule, _position} ->
        Enum.any?(rule.branches, &matches?(&1, branch, policy.long_lived_branches, default_branch))
      end)

    %{rule: rule, position: position, long_lived: long_lived?(policy, branch, default_branch)}
  end

  @doc "Whether `branch` is one of the policy's long-lived branches."
  def long_lived?(%__MODULE__{} = policy, branch, default_branch),
    do: Enum.any?(policy.long_lived_branches, &matches?(&1, branch, [], default_branch))

  defp matches?(@catch_all, _branch, _long_lived, _default_branch), do: true
  defp matches?("{default_branch}", branch, _long_lived, default_branch), do: branch == default_branch

  defp matches?("{long_lived_branches}", branch, long_lived, default_branch),
    do: Enum.any?(long_lived, &matches?(&1, branch, [], default_branch))

  defp matches?(pattern, branch, _long_lived, default_branch),
    do: Regex.match?(Regex.compile!("^(?:#{glob_source(pattern, default_branch)})$", "u"), branch)

  @doc """
  The policy's long-lived patterns as the source of one regular expression,
  which PostgreSQL's `~` reads as `long_lived?/3` does, so a query can keep
  the long-lived branches without reading every branch's name.
  """
  def long_lived_regex(%__MODULE__{} = policy, default_branch),
    do: "^(?:#{Enum.map_join(policy.long_lived_branches, "|", &glob_source(&1, default_branch))})$"

  # `**` matches across slashes; `*` and `?` stay within one segment.
  defp glob_source("{default_branch}", default_branch), do: Regex.escape(default_branch)

  defp glob_source(pattern, _default_branch) do
    pattern
    |> String.split("**")
    |> Enum.map_join(".*", fn part ->
      part
      |> Regex.escape()
      |> String.replace("\\*", "[^/]*")
      |> String.replace("\\?", "[^/]")
    end)
  end

  @doc """
  What the run does under the matched rule's `mode`: `{tests, coverage,
  reason, facts}`, `tests` `all` or `select` and `coverage` `test` or `run`.
  `evidence_needed` is a function, asked only when the mode depends on it,
  that returns `evidence_needed/4`'s answer. `reason` is why the scope needs
  fresh evidence, `evidence_recent` when it didn't, or `rule`; `facts` are
  what the checks read (`evidence_needed/4`), empty when none ran.
  """
  def resolve(mode, evidence_needed)
  def resolve("all", _evidence_needed), do: {"all", "run", "rule", %{}}
  def resolve("select", _evidence_needed), do: {"select", "run", "rule", %{}}

  def resolve(mode, evidence_needed) when mode in ["all_record", "auto"] do
    case evidence_needed.() do
      {nil, facts} -> {if(mode == "auto", do: "select", else: "all"), "run", "evidence_recent", facts}
      {reason, facts} -> {"all", "test", reason, facts}
    end
  end

  @doc """
  Why the scope needs fresh test-level evidence, as `{reason, facts}`, the
  reason nil when it doesn't, checked cheapest first: `no_baseline`,
  `tracked_file_changed` (a tracked file changed since the baseline),
  `baseline_diverged` (`changed_share`, a function returning
  `changed_share/3`'s answer, said so), `not_recorded_recently`
  (`recorded_at`, a function returning `last_recorded_at/2`'s answer, is
  nil or older than #{@max_recording_age_hours} hours at `now`), or
  `wide_reach` (`reach`, a function returning `widest_reach/3`'s answer,
  said so). Each function is asked only when every check before it passed,
  and `facts` holds what they returned: `measured_files`, `diff_files`,
  `changed_files`, `recorded_at`, `reach_path`, `reach_tests` and
  `evidence_tests`.
  """
  def evidence_needed(baseline, tracked_changed?, changed_share, recorded_at, reach, now \\ DateTime.utc_now())
  def evidence_needed(nil, _tracked_changed?, _changed_share, _recorded_at, _reach, _now), do: {"no_baseline", %{}}

  def evidence_needed(_baseline, true, _changed_share, _recorded_at, _reach, _now), do: {"tracked_file_changed", %{}}

  def evidence_needed(_baseline, false, changed_share, recorded_at, reach, now) do
    {diverged, facts} = Map.pop(changed_share.(), :diverged)

    if diverged do
      {"baseline_diverged", facts}
    else
      at = recorded_at.()
      facts = Map.put(facts, :recorded_at, at)
      since = DateTime.add(now, -@max_recording_age_hours * 3_600, :second)

      if at == nil or DateTime.before?(at, since) do
        {"not_recorded_recently", facts}
      else
        {wide, reach_facts} = Map.pop(reach.(), :wide)
        {if(wide, do: "wide_reach"), Map.merge(facts, reach_facts)}
      end
    end
  end

  @doc """
  The changed path the most of the baseline's tests executed, by the
  version of each test its runs confirmed, and whether more than
  #{@max_reach_percent}% of the tests with evidence did, as `%{wide,
  reach_path, reach_tests, evidence_tests}`: the path nil and its count 0
  when no test executed any of `changed_paths`, and nothing read for an
  empty diff. The ClickHouse read the
  decision makes too, so it's the last check.
  """
  def widest_reach(_project_id, _baseline, []), do: @no_reach
  def widest_reach(_project_id, %{run_ids: []}, _changed_paths), do: @no_reach

  def widest_reach(project_id, %{run_ids: run_ids, record: record}, changed_paths) do
    {diff_sql, diff_params} = Storage.strings_param("diff", Enum.uniq(changed_paths))

    # `widest` is read as an array: ClickHouse 25.7, the oldest supported
    # release, rejects a scalar tuple subquery that returns no row.
    """
    WITH base_versions AS (
      SELECT test_case_id, argMax(fileset_id, recorded_at) AS fileset_id FROM test_evidence_confirmations
      WHERE project_id = {project_id:Int64} AND scope = {scope:UInt64} AND test_run_id IN {run_ids:Array(UUID)}
      GROUP BY test_case_id
    ),
    reached AS (
      SELECT fileset_id, arrayJoin(arrayIntersect(paths, #{diff_sql})) AS path
      FROM test_evidence_filesets FINAL
      WHERE project_id = {project_id:Int64} AND fileset_id IN (SELECT fileset_id FROM base_versions)
    ),
    widest AS (
      SELECT r.path AS path, count() AS tests
      FROM base_versions AS b
      INNER JOIN reached AS r ON r.fileset_id = b.fileset_id
      GROUP BY r.path
      ORDER BY tests DESC, r.path
      LIMIT 1
    )
    SELECT (SELECT count() FROM base_versions), (SELECT groupArray(tuple(path, tests)) FROM widest)
    """
    |> Storage.query!(
      Map.merge(diff_params, %{
        project_id: project_id,
        run_ids: run_ids,
        scope: TestEvidence.scope(record.scheme, record.platform)
      })
    )
    |> Map.fetch!(:rows)
    |> case do
      [[total, []]] ->
        %{@no_reach | evidence_tests: total || 0}

      [[total, [{path, tests}]]] ->
        # More than the threshold: tests * 100 > total * percent.
        %{wide: tests * 100 > total * @max_reach_percent, reach_path: path, reach_tests: tests, evidence_tests: total}
    end
  end

  @doc """
  Whether more than #{@max_changed_percent}% of the repository files the
  baseline's runs measured, test files included, are among `changed_paths`,
  the run's diff from it, as `%{diverged, measured_files, diff_files,
  changed_files}`. A path the baseline didn't measure (another project's,
  documentation) doesn't count.

  The measured count is the one the fold stored on the baseline
  (`Baseline.measured_files`), counted from the runs' pinned reports only
  for a baseline written before it was stored. A diff too small to cross
  the threshold even if the baseline measured every path in it isn't read
  at all, its `changed_files` nil; otherwise the diff's measured paths are
  counted in chunks, stopping once past the threshold, so `changed_files`
  is exact below it and a lower bound above it.
  """
  def changed_share(project_id, %{run_ids: run_ids, record: record}, changed_paths) do
    changed_paths = Enum.uniq(changed_paths)
    diff_files = length(changed_paths)
    facts = %{diverged: false, measured_files: nil, diff_files: diff_files, changed_files: nil}

    if run_ids == [] or diff_files == 0 do
      facts
    else
      measured = record.measured_files || measured_files(project_id, run_ids)
      # More than the threshold: changed * 100 > measured * percent.
      limit = div(measured * @max_changed_percent, 100) + 1
      facts = %{facts | measured_files: measured}

      if measured == 0 or diff_files < limit do
        facts
      else
        query = measured_query(project_id, run_ids, Coverage.report_pins(project_id, run_ids))
        changed = count_changed(query, changed_paths, limit)
        %{facts | diverged: changed >= limit, changed_files: changed}
      end
    end
  end

  defp count_changed(query, changed_paths, limit) do
    changed_paths
    |> Enum.chunk_every(@changed_chunk)
    |> Enum.reduce_while(0, fn chunk, changed ->
      changed =
        changed +
          ClickHouseRepo.one(from(f in query, where: f.path in ^chunk, select: fragment("uniqExact(?)", f.path)))

      if changed >= limit, do: {:halt, changed}, else: {:cont, changed}
    end)
  end

  @doc """
  How many repository files the runs `run_ids` measured, test files
  included, read from their pinned reports (`Coverage.report_pins/2`): what
  a baseline of them stores (`Baseline.measured_files`).
  """
  def measured_files(_project_id, []), do: 0

  def measured_files(project_id, run_ids) do
    query = measured_query(project_id, run_ids, Coverage.report_pins(project_id, run_ids))
    ClickHouseRepo.one(from(f in query, select: fragment("uniqExact(?)", f.path)))
  end

  defp measured_query(project_id, run_ids, pins) do
    from(f in CoverageRunFile,
      where:
        f.project_id == ^project_id and f.test_run_id in ^run_ids and f.in_repository and
          fragment(
            "concat(toString(?), '/', toString(?), '/', toString(toUnixTimestamp64Micro(?)))",
            f.test_run_id,
            f.shard_index,
            f.inserted_at
          ) in ^pins
    )
  end

  @doc """
  When the baseline's scope (repository, scheme, platform) last recorded
  test-level evidence: when the newest run that reported it ran, among its
  live baselines (`Baseline.recorded_at`, or `ran_at` on a baseline written
  before it), or nil. A later run of a commit that didn't record makes a
  newer baseline holding the recording run, which stays as old as it is. Only evidence
  that made a baseline counts, so a recording that came back incomplete
  doesn't quiet the check; runs published without signatures never make one.
  """
  def last_recorded_at(project_id, %{repository_id: repository_id, record: record}) do
    Repo.one(
      from(b in Baseline,
        where:
          b.project_id == ^project_id and b.repository_id == ^repository_id and b.scheme == ^record.scheme and
            b.platform == ^record.platform and b.evidence_collected,
        select: max(coalesce(b.recorded_at, b.ran_at))
      )
    )
  end
end
