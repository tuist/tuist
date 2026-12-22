defmodule TuistWeb.TestSelection.RunTab do
  @moduledoc """
  The impact run a test run points to, in the test run's Selective Testing
  tab: the outcome, the counts and the baseline; then these
  tabs:

  - Tests: every requested test with its decision, the rule that decided it
    (badged "Skipped in code" when the run reported a selected test skipped:
    the test skipped itself, which only the run can tell), the shard and the
    estimated duration; each opens its test case run's
    Selective Testing tab (`TuistWeb.TestSelection.TestCaseRunTab`).
    Skipped tests, by coverage or in a module skipped by hash, are derived
    from the baseline run.
  - Modules: the tests per module. The test run page fills it with its
    module-level selective testing table instead when it has one.
  - Changed files: what changed since the baseline, the tracked-file
    pattern that matches each tracked one, and how many tests it selected.
    A run with coverage paths lists, and counts, only the changed files
    inside them by default, the ones selection considered; the Files filter
    lists every changed file instead.
  - Config: the coverage paths the run was scoped to, and the tracked-file
    patterns it used, each with where it comes from, warning when either
    list reached the 1,000 patterns a runs request takes, past which a
    client drops patterns.
  - Debug, for Tuist operators only: the trace of the rules that decided it.

  A fallback without a baseline shows the outcome and the Config tab only.

  Its query parameters are prefixed with `selection-` so they don't clash
  with the test run page's own.
  """
  use TuistWeb, :html
  use Noora

  import TuistWeb.Coverage.Components, only: [coverage_empty: 1, short_sha: 1, parent_dir: 1, tooltip_badge_cell: 1]
  import TuistWeb.TestSelection.Components

  alias Tuist.Accounts
  alias Tuist.Tests.Selections
  alias Tuist.Utilities.DateFormatter
  alias TuistWeb.Utilities.Query

  # The most `tracked_files` or `paths` a runs request takes.
  @pattern_limit 1000

  @tabs ~w(tests modules files config debug)
  @sort_fields ~w(decision name shard duration)

  @doc "What the tab shows before its data is loaded."
  def assign_defaults(socket) do
    Phoenix.Component.assign(socket,
      selection_summary: nil,
      selection_diff: nil,
      selection_files_count: nil,
      selection_plan: nil,
      selection_baseline_coverage?: false,
      selection_operator?: false,
      selection_tab: "tests",
      selection_filters: %{},
      selection_tests: [],
      selection_tests_meta: %{},
      selection_files: [],
      selection_files_meta: %{},
      selection_targets: []
    )
  end

  @doc """
  Loads what the tab shows for `selection_run`, the impact run the test run
  `test_run_id` points to, from the page's query `params`. The run's
  summary, diff and shard plan are loaded once and kept.
  """
  def assign_data(socket, selection_run, test_run_id, params) do
    socket =
      if socket.assigns.selection_summary do
        socket
      else
        [summary, diff, plan, baseline_coverage?] =
          Tuist.Tasks.parallel_tasks([
            fn -> Selections.run_summary(selection_run, test_run_id) end,
            fn -> Selections.get_diff(selection_run) end,
            fn -> Selections.shard_plan(selection_run) end,
            fn -> Selections.coverage?(selection_run.project_id, selection_run.baseline_sha) end
          ])

        Phoenix.Component.assign(socket,
          selection_summary: summary,
          selection_diff: diff,
          selection_files_count: diff && Selections.changed_files_count(selection_run, diff),
          selection_plan: plan,
          selection_baseline_coverage?: baseline_coverage?
        )
      end

    operator? = Accounts.tuist_operator?(socket.assigns[:current_user])
    socket = Phoenix.Component.assign(socket, :selection_operator?, operator?)
    tabs = tabs(selection_run, operator?)
    tab = if params["selection-tab"] in tabs, do: params["selection-tab"], else: List.first(tabs)

    socket
    |> Phoenix.Component.assign(:selection_tab, tab)
    |> assign_tab(tab, selection_run, test_run_id, params)
  end

  defp assign_tab(socket, "tests", run, test_run_id, params) do
    search = params["selection-search"] || ""
    decision = if params["selection-decision"] in ~w(selected skipped), do: params["selection-decision"], else: "any"
    reason = if params["selection-reason"] in reasons(run), do: params["selection-reason"], else: "any"
    shard = parse_shard(params["selection-shard"], socket.assigns.selection_plan)
    sort_by = if params["selection-sort-by"] in @sort_fields, do: params["selection-sort-by"], else: "decision"
    sort_order = if params["selection-sort-order"] == "desc", do: "desc", else: "asc"

    {rows, meta} =
      Selections.run_tests(run, test_run_id,
        search: search,
        decision: decision,
        reason: reason,
        shard: shard,
        sort_by: sort_by,
        sort_order: sort_order,
        page: parse_page(params["selection-page"])
      )

    Phoenix.Component.assign(socket,
      selection_tests: rows,
      selection_tests_meta: meta,
      selection_filters: %{
        search: search,
        decision: decision,
        reason: reason,
        shard: shard,
        sort_by: sort_by,
        sort_order: sort_order
      }
    )
  end

  defp assign_tab(socket, "files", run, _test_run_id, params) do
    search = params["selection-search"] || ""
    files = files_filter(run, params)

    {rows, meta} =
      case socket.assigns.selection_diff do
        nil ->
          {[], %{current_page: 1, total_pages: 1, total_count: 0}}

        diff ->
          Selections.changed_files(socket.assigns.selected_project, run, diff,
            search: search,
            tracked: files == "tracked",
            in_paths: files == "paths",
            page: parse_page(params["selection-page"])
          )
      end

    Phoenix.Component.assign(socket,
      selection_files: rows,
      selection_files_meta: meta,
      selection_filters: %{search: search, files: files}
    )
  end

  defp assign_tab(socket, "modules", run, _test_run_id, _params),
    do: Phoenix.Component.assign(socket, :selection_targets, Selections.run_targets(run))

  defp assign_tab(socket, _tab, _run, _test_run_id, _params), do: socket

  # A run with coverage paths lists the files inside them by default, the
  # ones selection considered; tracked files are always inside them.
  # `selection-tracked=true` is how links before the paths filter asked for
  # tracked files.
  defp files_filter(run, params) do
    options = files_filter_options(run)

    cond do
      params["selection-files"] in options -> params["selection-files"]
      params["selection-tracked"] == "true" -> "tracked"
      true -> List.first(options)
    end
  end

  defp files_filter_options(%{paths: []}), do: ~w(all tracked)
  defp files_filter_options(_run), do: ~w(paths all tracked)

  @doc "The query that searches the current tab for `search`."
  def search_query(uri, search), do: uri.query |> Query.put("selection-search", search) |> Query.drop("selection-page")

  # Debug is for Tuist operators only.
  defp tabs(run, operator?) do
    tabs = if Selections.selection?(run), do: @tabs, else: ["config"]

    if operator?, do: tabs, else: List.delete(tabs, "debug")
  end

  attr :selection_run, :map, required: true
  attr :summary, :map, required: true
  attr :diff, :any, required: true

  attr :files_count, :integer,
    default: nil,
    doc: "How many changed files the Changed files tab counts: those inside the run's coverage paths, when it has any."

  attr :plan, :any, required: true
  attr :baseline_coverage?, :boolean, required: true
  attr :tab, :string, required: true
  attr :uri, :any, required: true
  attr :project, :map, required: true
  attr :account, :map, required: true
  attr :test_run_id, :string, required: true
  attr :filters, :map, default: %{}
  attr :tests, :list, default: []
  attr :tests_meta, :map, default: %{}
  attr :files, :list, default: []
  attr :files_meta, :map, default: %{}
  attr :targets, :list, default: []
  attr :modules_count, :integer, default: nil
  attr :operator?, :boolean, default: false, doc: "Whether the viewer is a Tuist operator, who also sees the Debug tab."

  attr :evidence_recorded?, :boolean,
    default: true,
    doc:
      "False for a test run that recorded no per-test evidence (coverage off, evidence turned off, or its collection failed): it selected from the evidence other runs recorded."

  slot :modules,
    doc: "Replaces the Modules tab's table, for a test run with module-level selective testing data."

  def coverage_selection(assigns) do
    ~H"""
    <div class="tuist-coverage-selection" data-part="coverage-selection">
      <.card
        title={dgettext("dashboard_tests", "Coverage selection")}
        icon="filter"
        data-part="test-details"
      >
        <.card_section
          :if={
            !Selections.selection?(@selection_run) and
              !(@selection_run.policy && @selection_run.reason == "run_policy_all_tests")
          }
          data-part="selection-verdict-section"
        >
          <.alert
            id="test-selection-fallback"
            type="secondary"
            status="warning"
            size="large"
            title={
              dgettext("dashboard_tests", "Coverage not applied: %{reason}",
                reason: fallback_label(@selection_run.reason)
              )
            }
            description={
              Enum.join(
                Enum.reject(
                  [
                    fallback_description(@selection_run.reason),
                    dgettext(
                      "dashboard_tests",
                      "Every test in the modules selective testing left ran."
                    ),
                    @selection_run.matched_path
                  ],
                  &(&1 == "")
                ),
                " "
              )
            }
          />
        </.card_section>
        <.card_section
          :if={Selections.selection?(@selection_run)}
          data-part="test-details-section"
        >
          <div data-part="widgets">
            <.widget
              id="widget-selection-selected"
              title={dgettext("dashboard_tests", "Selected tests")}
              description={
                dgettext(
                  "dashboard_tests",
                  "Tests the selection kept, out of all requested, including those in skipped modules."
                )
              }
              value={"#{format_number(@summary.selected)} / #{format_number(@summary.requested)}"}
            />
            <.widget
              id="widget-selection-skipped"
              title={dgettext("dashboard_tests", "Skipped tests")}
              description={
                dgettext(
                  "dashboard_tests",
                  "Tests skipped out of all requested: those in skipped modules and those the changes since the baseline don't reach."
                )
              }
              value={format_number(@summary.skipped)}
            />
            <.widget
              id="widget-selection-skip-rate"
              title={dgettext("dashboard_tests", "Skip rate")}
              description={
                dgettext("dashboard_tests", "The share of requested tests that were skipped.")
              }
              value={"#{@summary.skip_rate}%"}
            />
            <.widget
              id="widget-selection-skipped-modules"
              title={dgettext("dashboard_tests", "Skipped modules")}
              description={
                dgettext(
                  "dashboard_tests",
                  "Test modules selective testing found not changed and skipped whole, out of all requested modules."
                )
              }
              value={"#{format_number(@summary.skipped_modules)} / #{format_number(@summary.modules)}"}
            />
            <.widget
              id="widget-selection-time-saved"
              title={dgettext("dashboard_tests", "Est. time saved")}
              description={
                dgettext(
                  "dashboard_tests",
                  "The skipped tests' durations in the baseline run, one after another."
                )
              }
              value={format_duration(@summary.skipped_duration)}
            />
          </div>
        </.card_section>
        <.card_section :if={@selection_run.policy} data-part="selection-policy-section">
          <.alert
            id="test-selection-policy"
            type="secondary"
            status="information"
            size="large"
            title={policy_decision(@selection_run.policy, @selection_run)}
            description={policy_reason(@selection_run.policy, @selection_run)}
          >
            <:action>
              <.button
                label={dgettext("dashboard_tests", "View branch rule")}
                variant="secondary"
                size="small"
                patch={"?#{@uri.query |> Query.put("selection-tab", "config") |> drop_tab_params()}"}
              />
            </:action>
          </.alert>
        </.card_section>
        <.card_section
          :if={Selections.has_baseline?(@selection_run)}
          data-part="selection-details-section"
        >
          <dl data-part="details">
            <div>
              <dt>{dgettext("dashboard_tests", "Baseline")}</dt>
              <dd>
                <.link_button
                  :if={@baseline_coverage?}
                  navigate={
                    "/#{@account.name}/#{@project.name}/tests/coverage/commits/#{@selection_run.baseline_sha}"
                  }
                  label={short_sha(@selection_run.baseline_sha)}
                  variant="secondary"
                  size="large"
                  underline
                />
                <span :if={!@baseline_coverage?}>
                  {short_sha(@selection_run.baseline_sha)}
                </span>
              </dd>
            </div>
            <div :if={!@evidence_recorded?} id="selection-evidence-not-recorded">
              <dt>{dgettext("dashboard_tests", "Evidence")}</dt>
              <dd>
                <.tooltip_badge_cell
                  id="selection-evidence-tooltip"
                  color="warning"
                  label={dgettext("dashboard_tests", "Not recorded")}
                  description={
                    dgettext(
                      "dashboard_tests",
                      "This run recorded no per-test evidence, because coverage or its evidence was off: it selected from the evidence other runs recorded, so the tests it passed are selected again until a run that records evidence passes them."
                    )
                  }
                />
              </dd>
            </div>
          </dl>
        </.card_section>
      </.card>

      <.tab_menu_horizontal>
        <.tab_menu_horizontal_item
          :for={tab <- tabs(@selection_run, @operator?)}
          selected={@tab == tab}
          label={tab_label(tab, assigns)}
          patch={"?#{@uri.query |> Query.put("selection-tab", tab) |> drop_tab_params()}"}
          replace={true}
        />
      </.tab_menu_horizontal>

      {tab_card(assigns)}
    </div>
    """
  end

  @doc "What the Selective Testing tab shows when the test run's impact run expired."
  def expired_selection(assigns) do
    ~H"""
    <.alert
      id="test-selection-expired"
      type="secondary"
      status="information"
      size="large"
      title={dgettext("dashboard_tests", "The coverage selection's details expired")}
      description={
        dgettext(
          "dashboard_tests",
          "This test run used coverage-based test selection, but its impact run is past retention."
        )
      }
    />
    """
  end

  defp tab_card(%{tab: "tests"} = assigns), do: tests_card(assigns)
  defp tab_card(%{tab: "files"} = assigns), do: files_card(assigns)
  defp tab_card(%{tab: "modules", modules: [_ | _]} = assigns), do: ~H"{render_slot(@modules)}"
  defp tab_card(%{tab: "modules"} = assigns), do: modules_card(assigns)
  defp tab_card(%{tab: "config"} = assigns), do: config_card(assigns)
  defp tab_card(%{tab: "debug"} = assigns), do: debug_card(assigns)
  defp tab_card(assigns), do: ~H""

  defp tests_card(assigns) do
    ~H"""
    <.card
      title={dgettext("dashboard_tests", "Tests")}
      icon="subtask"
      data-part="selection-tests-card"
    >
      <.card_section data-part="selection-table-section">
        <div data-part="filters">
          <.form
            for={%{}}
            id="search-selection-tests-form"
            phx-change="search-selection"
            phx-debounce="200"
          >
            <.text_input
              type="search"
              id="search-selection-tests"
              name="search"
              placeholder={dgettext("dashboard_tests", "Search...")}
              show_suffix={false}
              data-part="search"
              value={@filters.search}
            />
          </.form>
          <.dropdown
            id="selection-decision-dropdown"
            label={decision_filter_label(@filters.decision)}
            secondary_text={dgettext("dashboard_tests", "Decision:")}
          >
            <.menu_item
              :for={decision <- ~w(any selected skipped)}
              value={decision}
              label={decision_filter_label(decision)}
              patch={filter_patch(@uri, "selection-decision", decision)}
              selected={@filters.decision == decision}
            />
          </.dropdown>
          <.dropdown
            id="selection-reason-dropdown"
            label={reason_filter_label(@filters.reason)}
            secondary_text={dgettext("dashboard_tests", "Reason:")}
          >
            <.menu_item
              :for={reason <- ["any" | reasons(@selection_run)]}
              value={reason}
              label={reason_filter_label(reason)}
              patch={filter_patch(@uri, "selection-reason", reason)}
              selected={@filters.reason == reason}
            />
          </.dropdown>
          <.dropdown
            :if={@plan}
            id="selection-shard-dropdown"
            label={shard_filter_label(@filters.shard)}
            secondary_text={dgettext("dashboard_tests", "Shard:")}
          >
            <.menu_item
              value="any"
              label={shard_filter_label(nil)}
              patch={"?#{@uri.query |> Query.drop("selection-shard") |> Query.drop("selection-page")}"}
              selected={is_nil(@filters.shard)}
            />
            <.menu_item
              :for={index <- 0..(@plan.shard_count - 1)//1}
              value={to_string(index)}
              label={shard_filter_label(index)}
              patch={filter_patch(@uri, "selection-shard", index)}
              selected={@filters.shard == index}
            />
          </.dropdown>
        </div>

        <div :if={@tests != []} data-part="selection-table">
          <.table
            id="selection-tests-table"
            rows={@tests}
            row_key={& &1.test_case_id}
            row_navigate={&test_href(@account, @project, @test_run_id, @uri, &1)}
          >
            <:col
              :let={test}
              label={dgettext("dashboard_tests", "Test")}
              patch={column_sort_patch(@uri, @filters, "name")}
              sort_order={@filters.sort_by == "name" && @filters.sort_order}
            >
              <.text_and_description_cell label={test.name} description={test_location(test)} />
            </:col>
            <:col
              :let={test}
              label={dgettext("dashboard_tests", "Decision")}
              patch={column_sort_patch(@uri, @filters, "decision")}
              sort_order={@filters.sort_by == "decision" && @filters.sort_order}
            >
              <.decision_cell decision={test.decision} />
            </:col>
            <:col :let={test} label={dgettext("dashboard_tests", "Reason")}>
              <div data-part="cell" data-type="text">
                <span data-part="label">
                  {reason_label(test.reason)}
                  <%!-- Only the run knows a test skipped itself: the decision selected it before it ran. --%>
                  <.badge
                    :if={test.decision == "selected" and test.outcome == "skipped"}
                    label={dgettext("dashboard_tests", "Skipped in code")}
                    color="neutral"
                    style="light-fill"
                    size="medium"
                  />
                </span>
              </div>
            </:col>
            <:col
              :let={test}
              :if={@plan}
              label={dgettext("dashboard_tests", "Shard")}
              patch={column_sort_patch(@uri, @filters, "shard")}
              sort_order={@filters.sort_by == "shard" && @filters.sort_order}
            >
              <.text_cell label={
                if is_nil(test.shard_index), do: "–", else: format_number(test.shard_index)
              } />
            </:col>
            <:col
              :let={test}
              label={dgettext("dashboard_tests", "Est. duration")}
              patch={column_sort_patch(@uri, @filters, "duration")}
              sort_order={@filters.sort_by == "duration" && @filters.sort_order}
            >
              <.text_cell label={format_duration(test.duration)} icon="history" />
            </:col>
          </.table>
          <.pagination_group
            :if={@tests_meta.total_pages > 1}
            current_page={@tests_meta.current_page}
            number_of_pages={@tests_meta.total_pages}
            page_patch={fn page -> "?#{Query.put(@uri.query, "selection-page", page)}" end}
          />
        </div>

        <.coverage_empty
          :if={@tests == []}
          title={dgettext("dashboard_tests", "No test matches")}
          image="table"
          data-part="empty-selection-tests"
        />
      </.card_section>
    </.card>
    """
  end

  defp files_card(assigns) do
    ~H"""
    <.card
      title={dgettext("dashboard_tests", "Changed files")}
      icon="file"
      data-part="selection-files-card"
    >
      <.card_section data-part="selection-table-section">
        <div data-part="filters">
          <.form
            for={%{}}
            id="search-selection-files-form"
            phx-change="search-selection"
            phx-debounce="200"
          >
            <.text_input
              type="search"
              id="search-selection-files"
              name="search"
              placeholder={dgettext("dashboard_tests", "Search by path...")}
              show_suffix={false}
              data-part="search"
              value={@filters.search}
            />
          </.form>
          <.dropdown
            id="selection-files-dropdown"
            label={files_filter_label(@filters.files)}
            secondary_text={dgettext("dashboard_tests", "Files:")}
          >
            <.menu_item
              :for={files <- files_filter_options(@selection_run)}
              value={files}
              label={files_filter_label(files)}
              patch={files_filter_patch(@uri, files)}
              selected={@filters.files == files}
            />
          </.dropdown>
        </div>

        <.alert
          :if={@diff && @selection_run.dirty && @selection_run.reason == "dirty_checkout"}
          id="selection-files-dirty"
          type="secondary"
          status="information"
          size="small"
          title={dgettext("dashboard_tests", "Only the checkout's uncommitted changes are listed")}
        />

        <.alert
          :if={@diff && @diff.changed_files_count > length(@diff.changed_files)}
          id="selection-files-capped"
          type="secondary"
          status="information"
          size="small"
          title={
            dgettext("dashboard_tests", "Showing the first %{shown} of %{total} changed files",
              shown: format_number(length(@diff.changed_files)),
              total: format_number(@diff.changed_files_count)
            )
          }
        />

        <div :if={@files != []} data-part="selection-table">
          <.table id="selection-files-table" rows={@files} row_key={& &1.path}>
            <:col :let={file} label={dgettext("dashboard_tests", "File")}>
              <.text_and_description_cell
                label={Path.basename(file.path)}
                description={parent_dir(file.path)}
              />
            </:col>
            <:col :let={file} label={dgettext("dashboard_tests", "Change")}>
              <div data-part="selection-file-change">
                <.status_badge_cell
                  status={file_status(file.status)}
                  label={file_status_label(file.status)}
                />
                <.tooltip_badge_cell
                  :if={Map.get(file, :dirty) == true}
                  id={"selection-file-uncommitted-#{:erlang.phash2(file.path)}"}
                  label={dgettext("dashboard_tests", "Uncommitted")}
                  color="information"
                  description={
                    dgettext(
                      "dashboard_tests",
                      "The run's checkout had this change without committing it. It was compared by its working-tree contents, as a committed change is."
                    )
                  }
                />
              </div>
            </:col>
            <:col :let={file} label={dgettext("dashboard_tests", "Tracked")}>
              <.badge_cell
                :if={file.tracked}
                label={file.matched_pattern}
                color="warning"
                style="light-fill"
              />
              <.text_cell :if={!file.tracked} label="–" />
            </:col>
            <:col :let={file} label={dgettext("dashboard_tests", "Tests it selected")}>
              <.text_cell label={format_number(file.selected_tests_count)} />
            </:col>
          </.table>
          <.pagination_group
            :if={@files_meta.total_pages > 1}
            current_page={@files_meta.current_page}
            number_of_pages={@files_meta.total_pages}
            page_patch={fn page -> "?#{Query.put(@uri.query, "selection-page", page)}" end}
          />
        </div>

        <.coverage_empty
          :if={@files == []}
          title={files_empty_title(@diff, @selection_run)}
          description={files_empty_description(@diff, @selection_run, @filters)}
          image="table"
          data-part="empty-selection-files"
        />
      </.card_section>
    </.card>
    """
  end

  # The tab shows only for a run with a baseline, so a missing diff is either
  # a dirty checkout's whose uncommitted changes weren't kept (an older
  # client doesn't mark them) or one past retention.
  defp files_empty_title(nil, %{dirty: true}), do: dgettext("dashboard_tests", "Uncommitted changes")
  defp files_empty_title(nil, _run), do: dgettext("dashboard_tests", "The changed files expired")
  defp files_empty_title(_diff, _run), do: dgettext("dashboard_tests", "No file matches")

  defp files_empty_description(diff, _run, %{files: "paths", search: ""}) when not is_nil(diff),
    do:
      dgettext(
        "dashboard_tests",
        "None of the changed files are inside the run's coverage paths, so none selected a test. Pick All in the Files filter to list them."
      )

  defp files_empty_description(diff, run, _filters), do: files_empty_description(diff, run)

  defp files_empty_description(nil, %{dirty: true}),
    do:
      dgettext(
        "dashboard_tests",
        "The checkout had uncommitted changes, but none were kept: the client didn't mark which files they are, or they expired."
      )

  defp files_empty_description(nil, _run),
    do: dgettext("dashboard_tests", "The diff against the baseline is past retention.")

  defp files_empty_description(_diff, _run), do: nil

  # The run keeps every target, which the test run page's own module table
  # reads by name; the table shows them a page at a time.
  @modules_page_size 20

  defp modules_card(assigns) do
    page = (assigns.uri.query || "") |> URI.decode_query() |> Map.get("selection-page") |> parse_page()
    pages = max(div(length(assigns.targets) + @modules_page_size - 1, @modules_page_size), 1)
    page = min(page, pages)

    assigns =
      assign(assigns,
        targets_page: Enum.slice(assigns.targets, (page - 1) * @modules_page_size, @modules_page_size),
        targets_meta: %{current_page: page, total_pages: pages}
      )

    ~H"""
    <.card
      title={dgettext("dashboard_tests", "Modules")}
      icon="stack_2"
      data-part="selection-modules-card"
    >
      <.card_section data-part="selection-table-section">
        <div :if={@targets != []} data-part="selection-table">
          <.table
            id="selection-modules-table"
            rows={@targets_page}
            row_key={& &1.module_name}
            row_navigate={
              fn target ->
                "?#{@uri.query |> Query.put("selection-tab", "tests") |> drop_tab_params() |> Query.put("selection-search", target.module_name)}"
              end
            }
          >
            <:col :let={target} label={dgettext("dashboard_tests", "Module")}>
              <.text_cell label={target.module_name} />
            </:col>
            <:col :let={target} label={dgettext("dashboard_tests", "Selected")}>
              <.text_cell label={"#{format_number(target.selected)} / #{format_number(target.requested)}"} />
            </:col>
            <:col :let={target} label={dgettext("dashboard_tests", "Skip rate")}>
              <.text_cell label={"#{Selections.skip_rate(target.selected, target.skipped)}%"} />
            </:col>
            <:col :let={target} label={dgettext("dashboard_tests", "Why it runs")}>
              <.text_cell label={
                target.reasons |> Enum.sort() |> Enum.map_join(", ", &reason_label/1)
              } />
            </:col>
            <:col :let={target} label={dgettext("dashboard_tests", "Est. time saved")}>
              <.text_cell label={format_duration(target.estimated_skipped_duration)} icon="history" />
            </:col>
          </.table>
          <.pagination_group
            :if={@targets_meta.total_pages > 1}
            current_page={@targets_meta.current_page}
            number_of_pages={@targets_meta.total_pages}
            page_patch={fn page -> "?#{Query.put(@uri.query, "selection-page", page)}" end}
          />
        </div>
        <.coverage_empty
          :if={@targets == []}
          title={
            if @selection_run.requested_modules == [],
              do: dgettext("dashboard_tests", "Hashing left no module to decide"),
              else: dgettext("dashboard_tests", "The invocation requested no tests")
          }
          image="table"
        />
      </.card_section>
    </.card>
    <.card
      :if={@selection_run.skipped_modules != %{}}
      title={dgettext("dashboard_tests", "Skipped modules")}
      icon="stack_2"
      data-part="selection-skipped-modules-card"
    >
      <.card_section data-part="selection-table-section">
        <div data-part="selection-table">
          <.table
            id="selection-skipped-modules-table"
            rows={Selections.skipped_modules(@selection_run)}
            row_key={& &1.module_name}
          >
            <:col :let={module} label={dgettext("dashboard_tests", "Module")}>
              <.text_cell label={module.module_name} />
            </:col>
            <:col :let={module} label={dgettext("dashboard_tests", "Tests skipped")}>
              <.text_cell label={format_number(module.tests)} />
            </:col>
          </.table>
        </div>
      </.card_section>
    </.card>
    """
  end

  defp config_card(assigns) do
    page = (assigns.uri.query || "") |> URI.decode_query() |> Map.get("selection-page") |> parse_page()
    {patterns, meta} = Selections.tracked_patterns(assigns.project, assigns.selection_run, page: page)
    assigns = assign(assigns, tracked_patterns: patterns, tracked_patterns_meta: meta, pattern_limit: @pattern_limit)

    ~H"""
    <.card
      title={dgettext("dashboard_tests", "Config")}
      icon="settings"
      data-part="selection-config-card"
    >
      <.card_section :if={@selection_run.policy} data-part="selection-table-section">
        <div data-part="section-header">
          <h3 data-part="section-title">{dgettext("dashboard_tests", "Branch rules")}</h3>
          <span data-part="section-description">
            {dgettext(
              "dashboard_tests",
              "The branch rules as they were when the run asked. The first one matching its branch decided which tests ran and whether they recorded what each one executed."
            )}
          </span>
        </div>
        <div data-part="selection-table">
          <.table
            id="selection-branch-rules-table"
            rows={policy_rules(@selection_run.policy)}
            row_key={&"branch-rule-#{&1.position}"}
          >
            <:col :let={rule} label="#">
              <.text_cell label={"#{rule.position}"} />
            </:col>
            <:col :let={rule} label={dgettext("dashboard_tests", "Branches")}>
              <.text_cell label={rule.branches} />
            </:col>
            <:col :let={rule} label={dgettext("dashboard_tests", "Mode")}>
              <.text_cell label={rule.mode} />
            </:col>
            <:col :let={rule} label={dgettext("dashboard_tests", "This run")}>
              <.badge_cell
                :if={rule.matched}
                label={dgettext("dashboard_tests", "Matched")}
                color="information"
                style="light-fill"
              />
              <.text_cell :if={!rule.matched} label="–" />
            </:col>
          </.table>
        </div>
      </.card_section>
      <.card_section data-part="selection-table-section">
        <div data-part="section-header">
          <h3 data-part="section-title">{dgettext("dashboard_tests", "Coverage paths")}</h3>
          <span data-part="section-description">
            {if @selection_run.paths == [],
              do:
                dgettext(
                  "dashboard_tests",
                  "No coverage paths were configured, so every file of the repository counts."
                ),
              else:
                dgettext(
                  "dashboard_tests",
                  "Only changed files these patterns match were considered, before the tracked files below. A pattern starting with ! excludes the files it matches."
                )}
            <.link
              :if={coverage_paths_docs_url(@selection_run.build_system)}
              href={coverage_paths_docs_url(@selection_run.build_system)}
              target="_blank"
            >
              {dgettext("dashboard_tests", "Learn more")}
            </.link>
          </span>
        </div>
        <.pattern_limit_alert
          :if={length(@selection_run.paths) >= @pattern_limit}
          id="selection-coverage-paths-limit"
          title={
            dgettext(
              "dashboard_tests",
              "The run sent %{limit} coverage paths, the most a run takes. The client may have dropped the rest.",
              limit: format_number(@pattern_limit)
            )
          }
        />
        <div :if={@selection_run.paths != []} data-part="selection-table">
          <.table id="selection-coverage-paths-table" rows={@selection_run.paths} row_key={& &1}>
            <:col :let={path} label={dgettext("dashboard_tests", "Pattern")}>
              <.text_cell label={path} />
            </:col>
            <:col :let={path} label={dgettext("dashboard_tests", "Effect")}>
              <.text_cell label={
                if String.starts_with?(path, "!"),
                  do: dgettext("dashboard_tests", "Excludes"),
                  else: dgettext("dashboard_tests", "Includes")
              } />
            </:col>
          </.table>
        </div>
      </.card_section>
      <.card_section data-part="selection-table-section">
        <div data-part="section-header">
          <h3 data-part="section-title">{dgettext("dashboard_tests", "Tracked files")}</h3>
          <span data-part="section-description">
            {dgettext(
              "dashboard_tests",
              "A change to a file these patterns match runs every test. A pattern starting with ! excludes the files it matches."
            )}
            <.link href={tracked_files_docs_url(@selection_run.build_system)} target="_blank">
              {dgettext("dashboard_tests", "Learn more")}
            </.link>
          </span>
        </div>
        <.pattern_limit_alert
          :if={length(@selection_run.tracked_files) >= @pattern_limit}
          id="selection-tracked-files-limit"
          title={
            dgettext(
              "dashboard_tests",
              "The run sent %{limit} tracked-file patterns, the most a run takes. The client may have dropped the rest, so changes to their files no longer run every test.",
              limit: format_number(@pattern_limit)
            )
          }
        />
        <div data-part="selection-table">
          <.table id="selection-tracked-files-table" rows={@tracked_patterns} row_key={& &1.pattern}>
            <:col :let={tracked} label={dgettext("dashboard_tests", "Pattern")}>
              <.text_cell label={tracked.pattern} />
            </:col>
            <:col :let={tracked} label={dgettext("dashboard_tests", "Source")}>
              <.text_cell label={tracked_pattern_source(tracked, @selection_run)} />
            </:col>
            <:col :let={tracked} label={dgettext("dashboard_tests", "This run")}>
              <.badge_cell
                :if={tracked.pattern == @selection_run.matched_pattern}
                label={
                  dgettext("dashboard_tests", "Matched %{path}", path: @selection_run.matched_path)
                }
                color="warning"
                style="light-fill"
              />
              <.text_cell :if={tracked.pattern != @selection_run.matched_pattern} label="–" />
            </:col>
          </.table>
          <.pagination_group
            :if={@tracked_patterns_meta.total_pages > 1}
            current_page={@tracked_patterns_meta.current_page}
            number_of_pages={@tracked_patterns_meta.total_pages}
            page_patch={fn page -> "?#{Query.put(@uri.query, "selection-page", page)}" end}
          />
        </div>
      </.card_section>
    </.card>
    """
  end

  attr :id, :string, required: true
  attr :title, :string, required: true

  defp pattern_limit_alert(assigns) do
    ~H"""
    <.alert id={@id} type="secondary" status="warning" size="small" title={@title} />
    """
  end

  defp debug_card(assigns) do
    ~H"""
    <.card
      title={dgettext("dashboard_tests", "Debug")}
      icon="settings"
      data-part="selection-debug-card"
    >
      <.card_section data-part="selection-table-section">
        <div :if={@selection_run.rule_trace != []} data-part="selection-table">
          <.table
            id="selection-rule-trace-table"
            rows={Enum.with_index(@selection_run.rule_trace)}
            row_key={fn {entry, index} -> "#{index}-#{entry.rule}" end}
          >
            <:col :let={{entry, _index}} label={dgettext("dashboard_tests", "Rule")}>
              <.text_cell label={entry.rule} />
            </:col>
            <:col :let={{entry, _index}} label={dgettext("dashboard_tests", "Selected")}>
              <.text_cell label={format_number(entry.selected)} />
            </:col>
            <:col :let={{entry, _index}} label={dgettext("dashboard_tests", "Skipped")}>
              <.text_cell label={format_number(entry.skipped)} />
            </:col>
            <:col :let={{entry, _index}} label={dgettext("dashboard_tests", "Verdict")}>
              <.badge_cell
                label={entry.verdict}
                color={if String.starts_with?(entry.verdict, "abort"), do: "warning", else: "neutral"}
                style="light-fill"
              />
            </:col>
          </.table>
        </div>
        <.coverage_empty
          :if={@selection_run.rule_trace == []}
          title={dgettext("dashboard_tests", "No rule ran")}
          image="table"
          data-part="empty-selection-rule-trace"
        />
      </.card_section>
      <.card_section data-part="selection-tracked-files-section">
        <dl data-part="details">
          <div :if={@selection_run.reason != ""}>
            <dt>{dgettext("dashboard_tests", "Reason")}</dt>
            <dd id="selection-reason">
              {"#{fallback_label(@selection_run.reason)} (#{@selection_run.reason})"}
            </dd>
          </div>
          <div :if={@selection_run.matched_path != ""}>
            <dt>{dgettext("dashboard_tests", "Matched path")}</dt>
            <dd id="selection-matched-path">{@selection_run.matched_path}</dd>
          </div>
          <div :if={@selection_run.matched_pattern != ""}>
            <dt>{dgettext("dashboard_tests", "Matched pattern")}</dt>
            <dd id="selection-matched-pattern">{@selection_run.matched_pattern}</dd>
          </div>
        </dl>
      </.card_section>
    </.card>
    """
  end

  defp tab_label("tests", %{summary: summary}),
    do: dgettext("dashboard_tests", "Tests (%{count})", count: format_number(summary.requested))

  # Without a stored diff the count is unknown, not zero.
  defp tab_label("files", %{diff: nil}), do: dgettext("dashboard_tests", "Changed files")

  defp tab_label("files", %{diff: diff, files_count: count}),
    do: dgettext("dashboard_tests", "Changed files (%{count})", count: format_number(count || diff.changed_files_count))

  defp tab_label("modules", %{selection_run: run} = assigns),
    do:
      dgettext("dashboard_tests", "Modules (%{count})",
        count: format_number(assigns.modules_count || length(run.requested_modules) + map_size(run.skipped_modules))
      )

  defp tab_label("config", _assigns), do: dgettext("dashboard_tests", "Config")
  defp tab_label("debug", _assigns), do: dgettext("dashboard_tests", "Debug")

  # A test that ran opens its test case run's Selective Testing tab. Either
  # page carries this tab as `from`, so its back button returns here.
  defp test_href(account, project, test_run_id, uri, %{test_case_run_id: id}) when is_binary(id) and id != "",
    do:
      "/#{account.name}/#{project.name}/tests/test-cases/runs/#{id}?" <>
        URI.encode_query(tab: "selective-testing", from: run_path(account, project, test_run_id, uri))

  # A test without a run in the test run, such as a skipped one, still has
  # its part in this selection, on a page scoped to the test run.
  defp test_href(account, project, test_run_id, uri, test),
    do:
      "/#{account.name}/#{project.name}/tests/test-runs/#{test_run_id}/test-cases/#{test.test_case_id}?" <>
        URI.encode_query(from: run_path(account, project, test_run_id, uri))

  defp run_path(account, project, test_run_id, %URI{query: query}) when query not in [nil, ""],
    do: "/#{account.name}/#{project.name}/tests/test-runs/#{test_run_id}?#{query}"

  defp run_path(account, project, test_run_id, _uri),
    do: "/#{account.name}/#{project.name}/tests/test-runs/#{test_run_id}"

  defp drop_tab_params(query) do
    Enum.reduce(
      ~w(selection-search selection-decision selection-reason selection-shard selection-tracked selection-files selection-sort-by selection-sort-order selection-page),
      query,
      &Query.drop(&2, &1)
    )
  end

  defp filter_patch(uri, key, value), do: "?#{uri.query |> Query.put(key, value) |> Query.drop("selection-page")}"

  defp files_filter_patch(uri, files),
    do: filter_patch(%{uri | query: Query.drop(uri.query, "selection-tracked")}, "selection-files", files)

  defp column_sort_patch(uri, filters, column) do
    order =
      cond do
        filters.sort_by != column -> if column == "duration", do: "desc", else: "asc"
        filters.sort_order == "asc" -> "desc"
        true -> "asc"
      end

    "?#{uri.query |> Query.put("selection-sort-by", column) |> Query.put("selection-sort-order", order) |> Query.drop("selection-page")}"
  end

  # A fallback that found its baseline lists its tests under its own reason.
  defp reasons(run) do
    if Selections.counted_fallback?(run),
      do: [run.reason | Selections.skipped_reasons()],
      else: Selections.selected_reasons() ++ Selections.skipped_reasons()
  end

  defp decision_filter_label("any"), do: dgettext("dashboard_tests", "Any")
  defp decision_filter_label(decision), do: decision_label(decision)

  defp shard_filter_label(nil), do: dgettext("dashboard_tests", "Any")
  defp shard_filter_label(index), do: dgettext("dashboard_tests", "Shard %{index}", index: index)

  defp reason_filter_label("any"), do: dgettext("dashboard_tests", "Any")
  defp reason_filter_label(reason), do: reason_label(reason)

  defp tracked_pattern_source(%{default: true}, _run), do: dgettext("dashboard_tests", "Tuist default")
  defp tracked_pattern_source(_tracked, run), do: tracked_files_config(run.build_system)

  defp files_filter_label("paths"), do: dgettext("dashboard_tests", "In coverage paths")
  defp files_filter_label("tracked"), do: dgettext("dashboard_tests", "Tracked")
  defp files_filter_label(_files), do: dgettext("dashboard_tests", "All")

  defp format_duration(duration), do: DateFormatter.format_duration_from_milliseconds(duration)

  defp parse_shard(_value, nil), do: nil

  defp parse_shard(value, plan) do
    case Integer.parse(value || "") do
      {index, ""} when index >= 0 and index < plan.shard_count -> index
      _ -> nil
    end
  end

  defp parse_page(page) do
    case Integer.parse(page || "") do
      {page, ""} when page > 0 -> page
      _ -> 1
    end
  end
end
