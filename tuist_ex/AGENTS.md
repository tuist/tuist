# Tuist Elixir integration

`Analytics.BuildMetadata` enriches compile reports only, using existing string-valued custom metadata. Do not add probes or larger budgets to shared test metadata/HTTP shaping. Explicit values win; automatic observations fill spare slots within 20 unless credential-free discovery advertises up to 64. No scheduler-to-CPU inference, environment dumps, runner names without opt-in, auth forwarding, persistent discovery cache or metadata-related POST retries. See `server/docs/build-metadata.md` for semantics and rollout.

This independently published Hex package provides `mix tuist.login` with browser,
email/password, and continuous integration authentication, `mix tuist.test`
which installs an ExUnit formatter and posts a test-run payload to
`POST /api/projects/:acc/:proj/tests` with `build_system: "mix"`, and
`mix tuist.compile` which attaches an after-compiler hook to Mix's Elixir and
app compilers and posts a compile record with per-diagnostic granularity to
`POST /api/projects/:acc/:proj/mix/builds`. `CompileProfile` adds the per-file
profile: compile and wait durations come from the compiler's `--profile time`
output, while a tracer timestamps when each file started and each module
became available. Offsets are milliseconds from the start of the compile. A
wait is placed right before the module it waited on became available; when
that moment was not observed its offset stays `nil` rather than being guessed.
Both tasks take the command line of the task they wrap (`Args.split/2` keeps
only their own options), so projects alias them as `test` and `compile`.
`Args.run_wrapped/3` exists because of that alias: called by its own name, a
Tuist task would follow the alias back to itself and Mix would do nothing.
`mix tuist.compile` must never write the shared `:analytics_options`; under
the alias it runs inside `mix tuist.test`, which owns them. A compile with no profiled files is not reported unless dependency-cache observations exist or a compiler/diagnostic indicates failure, since compilers can return `:ok` without doing any work. Eligible already-current dependency outputs produce `local_hit` observations with reason `up_to_date`; these builds are not idle and carry no inferred savings or I/O measurements. Retries (`--retries`,
`TUIST_TEST_RETRIES`, `tuist: [test_retries:]`) rerun failed tests with
`mix tuist.test --failed` in a child process whose formatter writes outcomes
to a file instead of submitting; the parent runs the suite with `--raise` so
a passing retry can turn the exit code green, merges the attempts as
repetitions and submits once. Sharding (`Shards`, `mix tuist.test.build`) plans with ExUnit modules, since
that is what runs report timings for, discovered by parsing the test files
without loading them, and runs test files, since that is what Mix can
select. Each reported module carries an `execution_mode` (`parallel` for
`async: true`, `serial` otherwise, from the test's `:async` tag). The plan
request declares `concurrent_modules`, the units whose module says
`use ..., async: true`, read from the same parse; the server measures how many ran at once from
earlier shards' reported modes and durations, and balances the shards' wall
clock rather than their summed module durations. The build archive materializes dependency `deps/*/priv` directories whose
real paths stay inside the checkout, including native libraries generated in
`deps/` that are absent on cold workers. Preserve project `priv` links so nested
checkout-relative resources (such as published agent skills) keep their original
base directory. Other symbolic links travel as a list,
because `:erl_tar` refuses escaping links; links are recreated only when they
stay inside the checkout. Do not follow nested or ancestor symlinks when
materializing `priv`, which could package files outside the checkout. A shard that cannot fetch its plan fails rather than
running everything. The downloaded build is unpacked beside the build
directory and swapped in whole, and a link is recreated only below real
directories and pointing inside the checkout. Retries and muting never recover a suite
that `--max-failures` cut short (the formatter notes `:max_failures_reached`)
or one with a module that failed outside its tests, such as an `on_exit` from
`setup_all` raising after they passed (`:module_finished`),
forwarded arguments are never deduplicated, and a Tuist task started outside
the test environment re-executes itself in it (`Args.ensure_env/3`) because
switching `Mix.env` after the task was found leaves `dev`'s dependency paths
loaded. That process and the retries run through `Subprocess.run/3`, which
hands them this process's terminal; do not relay their output through
`System.cmd/3`, whose byte chunks can split a UTF-8 character and crash the run. `CompileReporter` stops after each build and trims a build to the
server's limits (see `Tuist.Mix.limits/0`) rather than have it refused. The tracer also records every reference a file makes to another module,
deduplicated in its own table because they arrive by the million, and
`CompileProfile` turns them into the project's file dependency graph with
`mix xref`'s kinds (`compile`, `export`, `runtime`). Only project files are
kept; a module not compiled in this run is resolved through its compiled file
in the build directory. The same profile output also reports work around the files (type checking,
writing modules to disk); a line is printed when its work ends, so its arrival
time minus its duration is the start. Other Mix compilers are timed from
`after_compiler` hooks: each starts when the previous one finishes, so the
first compiler in the list has no known start and is not reported.
`MachineMetrics` samples CPU and memory through Erlang's operating-system
monitor and network and disk throughput (bytes per second) from the
machine-wide counters in `IOCounters`: `/proc` on Linux, `netstat` and `ioreg`
on macOS, since Erlang has no direct binding for those. Always pass `-n` to
`netstat`; without it the command resolves names and can take seconds.
While Mix compiles dependencies it prunes the OTP code paths, even for
applications that are already running, and `Application.ensure_all_started/1`
does not restore them. Put every OTP application used from a task back on the
path with `Mix.ensure_application!/1` before starting it (`:inets` and `:ssl`
in `TuistEx.HTTP`, `:os_mon` in `MachineMetrics`). It shares the Tuist credential
file and uses the command line tool's refresh lock path. With `--cover`, `mix tuist.test` reports line coverage (`Analytics.Coverage`)
with every run, and on CI or with `--cover` the Git history (`Analytics.GitHistory.enabled?/2`, off with
`TUIST_GIT_UPLOAD_ENABLED=false`), so the formatter runs in `{:defer, owner}`
mode then. The formatter reads the counters at
`suite_finished`: every test has run, and Mix's coverage tool has neither
written its report nor, in an umbrella, restarted `cover` for the next
application. A run is
partial only when its own arguments pick tests; the files a shard appends are
not counted. Every `--cover` run, sharded or not, counts natively: it compiles
the project as `mix test` would, recompiles the modules from their debug info
with `line_coverage` (`Coverage.instrument/1`; the Elixir compiler skips the
pass that adds the counters), keeping chunks only Elixir writes and skipping
modules that already carry the counters, so `mix tuist.test.build --cover`
does it once for every shard. Erlang instruments only a module's own file, so
a module with a template compiled in after a `-file` attribute (Phoenix, EEx)
is instrumented with `sys_coverage` with those attributes naming its own
source, which then go back as they were. The counters keep their real lines
and are numbered in order; the file and line of each, by number, are a
`TCov` chunk in the module's build (`Coverage.counter_ids/1`), and the
readers ask `:code.get_coverage(:cover_id_line, …)` for such a module
(`Coverage.counter_level/1`), `:line` otherwise. A module without the chunk,
such as a Mimic copy loaded from memory, counts its own source by line.
Only files in the project count; a dependency's macro that keeps
its own location gets no counters. Keep stack traces naming the template, and its compile info claiming
`line_coverage`, which Mimic's copies and the already-instrumented check read.
External resources come from Mix's compile manifest (`Coverage.resources/2`),
which names them for every module of a source; a split Gettext backend's
`.po` goes only to the `<Backend>.T_<locale>_<domain>` module compiled from it.
It then switches the runtime to line
counters (`Coverage.enable_native/1`: `code:set_coverage_mode/1` applies after
boot only to explicitly loaded code, so every module of the build is loaded
then, before the application starts) and drops Mix's `--cover` and
`--export-coverage`. It then does what Mix's tool would print and enforce
itself: the formatter reads `Coverage.module_lines/1` at `suite_finished`
(Mimic swaps its copies back after the suite) into the deferred payload, and
the task prints Mix's per-module summary (`Analytics.CoverageSummary`) after
the run and registers `exit({:shutdown, 3})` below `summary: [threshold: N]`
(90 by default; `summary: false` turns both off); shards get neither, retries
keep the first run's counts, and a project setting `:output` is warned that no
HTML is written. An
umbrella's root, a runtime without the JIT, and a project that sets its own
`test_coverage` tool (excoveralls) keep Mix's tool and read `cover`'s
counters; a shard doing so exports instead of meeting the threshold. The
formatter's `init`, which runs after the test helper and before any test,
has Mimic swap the modules it marked to copy (`Mimic.Coordinator` on
Mimic 2.4+, `Mimic.Server` before) right away
(`Mimic.calls(module, :module_info, 0)`), without `cover`: Mimic compiles
each original under `<Module>.Mimic.Original.Module` with the module's own
options, which carry the native counters, and the snapshot maps those back
to the original. A swap replaces the code that counted the calls made while
the application started, so their counters are read first and added to the
copy's. Mimic swaps the modules back only after the suite, once the
formatter has read the counters at `suite_finished`. The snapshot reads the
native counters of every module of the build, loading those the run never
did, and leaves out Mimic's proxies. Paths are relative to the Git root, a build compiled elsewhere is
matched by path suffix, the OTP application is the target, and files under the
test paths are test code. A line belongs to the function whose clause head
starts closest above it. Generated functions (`__*`, `module_info`), such as
those on a `defmodule`, `schema` or `use` line, are not listed, but their
lines still count for the file, as `cover` and Mix count them; the file page
says how many covered lines no listed function owns. Coverage whose
uncompressed size is past the server's inline threshold is uploaded first,
compressed (`/tests/coverage/uploads`): the server holds a run's body to its
limit after inflating it. So is coverage the rest of the report leaves no
room for (`Coverage.attach/4`'s budget). Retries never carry
`--cover`. Every test report carries `coverage_enabled` (`--cover` or not), which the
server reads to tell a run selection emptied from one without coverage; unsigned
reports drop it with the other coverage fields. `mix tuist.coverage.complete` signals the commit's coverage
complete, as `tuist coverage complete` does. Tests that start or stop `cover`
must leave a running cover server alone: under `mix test --cover` it is Mix's.
`Env.git_commit_sha/2` reports the checkout's HEAD, as the command line tool
does: on a pull request's merge ref (`refs/pull/N/merge`) that is the merge
commit the run measured, which the server keeps on the pull request's ref, off
the branch. `GIT_COMMIT` still wins.
`Git` and `Analytics.GitHistory` port the command line tool's Git history
collection (`GitController+History.swift`, `GitHistoryParser.swift`,
`GitHistoryService.swift`) and must stay in step with it, since the server
compares what both report: the merge base with the CI provider's base branch,
the base branch's commit, the commits within the window reachable from the
head and from that commit when the checkout has it (a shallow boundary's
parents read from the commit objects), and whether the checkout is dirty
(`git status --porcelain --untracked-files=no`: untracked files don't count,
for coverage or for selection, whose diff leaves them out). A dirty run's impact
request also sends `uncommitted_files` (`Git.uncommitted_files/1`: every tracked
change against HEAD with its working-tree and HEAD blobs, fallbacks included),
which is what lets the server use it as a baseline; the command line tool sends it
too, the Gradle plugin doesn't yet. What reaches the remote
is `Git.history/4`'s `remote_access`: `:history` only with `--cover` (the base
branch fetched and a shallow clone deepened within the server's budget until
the merge base is found), `:base_head` otherwise (a checkout without the base
branch gets its latest commit from one `git ls-remote`, killed at the budget),
`:none` with `TUIST_GIT_UNSHALLOW_ENABLED=false`. Every remote call is a round
trip whatever it transfers, which is why only coverage fetches.
`Git.connected_history/5` then closes the gap a shallow clone leaves between
the run's commits and the server's: the server places a commit on its branch
from the parents it has when the commit arrives, so a depth-1 push whose
parent another run has not uploaded yet would leave that parent off the branch
for good. It takes the first parents the clone stops at on the first-parent
chain of each head the run reports (the commit, and the base branch's when the
checkout has it; a chain that ends at a root or at the history window has
none), asks which of them the server lacks (`GitHistory.collect/4` asks
`commits/missing`; a server that cannot be asked counts as having them), and
while any is missing deepens through the base branch, or the run's own on a
push, with the merge base's steps and bounds (`--filter=blob:none`, 50 then
doubling, within the window and one budget, stopping at a failed fetch; with
`--refmap=`, so the checkout's `origin/<branch>` does not move) and lists the
commits again; a parent a fetch leaves out of reach (the remote's branch was
rewritten) is dropped rather than fetched for again. Only with `:history`
access and a branch to name, fetched through its full ref
(`refs/heads/<branch>`, never read as a tag or an option), and only on CI
(`Env.ci?/1`): the fetch turns the clone into a partial one, which a
developer's own clone must not become.
`GitHistory.publish/2` sends the commits the server lacks and the branch heads
(the run's, and the base branch's when it differs, listed or not: it is how
the default branch's head advances between its own runs) before the runs are
submitted, since ingestion reads which commits the default branch reached;
With `--cover`, `GitHistory.sync/2` sends the commits, branch heads and the
checked-out commit's files together (`…/git-history/missing`, a PUT, then
`…/git-history`, each one deflated JSON request) and remembers `files_stored`, so neither selection nor the
report asks again, and, once a sync went through, that it did, so the report doesn't send it again; against a server without those endpoints it is `publish/2`.
`GitHistory.upload_listing/2` sends the checked-out commit's files after
them when that didn't store them: once per commit, through `GitHistory.upload_files/5`
(`files/missing`, then a deflated `git diff --raw -z` against the server-offered
base that changes the fewest paths, or `git ls-tree -r -z` without one, PUT to
the signed URL, then `files`), falling back to the batched JSON listing of a
clean checkout only when the server answers 404. Coverage-based selection
uploads them before deciding and lets the server resolve the baseline and diff
(`resolve_baseline`). When this run's files aren't
stored (`pending`, which the server is still writing, a failed upload, or no remote
URL) it still lets the server decide, sending why as `fallback_reason`
(`commit_files_pending`, `commit_files_unavailable`); a server that then can't diff
the stored files records a fallback with that reason, or `diff_unavailable`, and
every test runs. Only against a server whose files endpoints answer 404 does it
ask for the baseline and send its own diff. Git's standard error is discarded and nothing here ever fails a run.
Server ingestion and
dashboard presentation belong in `server/`.

- `lib/tuist_ex/analytics/contract.ex` carries the wire contract version the
  plugin was built against. Bump it whenever the payload gains a required field
  or a semantic change downstream would misread an older client's shape.
- The server answers a test report with 200 once it is validated and stored (the usual `Test` body with no `test_case_runs`), and writes the run in a job, so a large run no longer outlasts the submit's 60-second deadline. Every 2xx is a successful submit and nothing reads the body; keep it that way, since releases already published depend on it. The run, its test cases and its coverage evidence appear (and coverage-based selection can use them) only once that job wrote them.
- `lib/tuist_ex/analytics/ex_unit_formatter.ex` is a `GenServer` implementing
  ExUnit's formatter callbacks. Submission failures are logged through the
  passed shell function and swallowed. A submission failure never changes the
  exit code of `mix test`.
- `Auth.reporting_token/1` allows missing credentials only for a private destination advertising boolean `network_trusted_report_publishing: true` at `GET /.well-known/tuist.json`. No client opt-in is needed; legacy environment/project flags are ignored. Discovery sends no credentials, actor claim or report body, does not follow redirects, and is not persisted across commands. Older/disabled/malformed/unavailable discovery never permits unsigned reporting. Present files/tokens and supplied CI/workload OIDC (including `TUIST_OIDC_TOKEN`) must authenticate or fail, never downgrade; preserve corrupt/rejected credentials. Share destination resolution with analytics, including umbrella root `project_config`. Normalize credential filename host case/trailing dots, inspect legacy aliases, and fail closed on unreadable directories rather than interpreting inspection errors as absence. Hosted reporting preserves ordinary authenticated token/OIDC fallback; self-hosted OIDC exchanges reuse the VM's source- and account-bound token cache. Preserve authenticated-only fallback for an empty environment token or a stale stored token when valid stored/OIDC credentials are available; no failed fallback may reach discovery. Mode probes inspect credential/OIDC presence without refreshing, locking, writing or exchanging tokens; only discovery may perform network I/O. Dangling credential files and directory ancestors are errors, not absence. Only POST `/tests` and `/mix/builds` use this resolver. Strip privileged references and Git origins from unsigned payloads and skip coverage/history uploads before they are attempted; preserve local coverage and authenticated behavior. Unsigned `/tests` additionally omits unused contract/runtime/custom metadata so it works with earlier strict server allowlists; do not strip those fields from authenticated tests or Mix builds. Exercise the actual formatter payload and absent/null/future actor response fields in transport regressions. Reads, shards and archives retain ordinary authentication.
- `Analytics.HTTP.submit_mix_build/2` retries once without `local_hit`/`up_to_date` observations only after HTTP 400 with the explicit cache-validation message or a schema enum-error line. Older validators can reject those observations before the controller runs; preserve all other report fields and existing cache events, including the build ID. Keep retries bounded inside the original reporter deadline, with no fallback on authentication, transport or other validation messages. The legacy schema renderer omits field paths, so an enum rejection can also concern a retained field; the single retry must preserve that field and propagate its continued rejection. Log this compatibility fallback through `Report.debug/1`. Automatic package publishing and server deployment are independent, so prose about server-first deployment is not a compatibility guarantee.
- `Analytics.Actor` adds an optional, unverified `x-tuist-actor-id` only to build/test report POSTs. Resolve explicit `TUIST_ACTOR_ID`, runtime `:actor_id`, then project `:actor_id`. Never infer usernames or send a claim by default. Empty/invalid overrides omit the claim instead of falling back. Attribution never changes `Auth.token/1`, endpoints, JSON bodies or upload/read/shard requests; older servers ignore this header.
- `Analytics.Quarantine` reads every page of the project's quarantined test cases before `mix tuist.test` runs; a failed page applies nothing, and a failed read runs every test with a warning (missing project or credentials skip it silently, so a plain `mix test` alias never breaks locally). Identities are `{module, describe or "", name}`, as the formatter reports them. ExUnit filters match one tag at a time, so a skipped test is excluded by its full name (`--exclude test:"test <describe> <name>"`), added to the main run and to retries (`--failed` reruns tests that failed before they were skipped); the formatter names, after the summary (`terminate/2`), same-named tests in other modules that the filter left out and skipped tests an include filter or another test type let run. Muted tests take the `--raise` path retries use, so they are not applied with `--warnings-as-errors` (in any form `mix test` accepts, `--warnings-as-errors=true` included) or from an umbrella's root; a complete run whose failed cases are all muted passes and is reported with status `success`, each case keeping its own failure. `--no-quarantine` bypasses all of it. A `--cover` run reports what else it left out, as the Xcode CLI does: the tests it ran in `only_test_identifiers` when its arguments narrowed it (`Coverage.narrowed?/1`), otherwise, in `skip_test_identifiers` (which also marks the coverage partial), the tests its own `--exclude` options left out (`Coverage.excluded_tags/1` against ExUnit's `"due to <tag> filter"` reason) and the ones sharing a quarantined test's name. The test helper's own exclusions define the suite, as an Xcode test plan does, and are never reported, as percent-encoded `Module/describe/name`. Quarantine skips are never reported: they lower coverage on purpose.
- Coverage-based test selection (`tuist: [selective_testing: [strategy: :coverage]]`) selects in any run on CI (`Env.ci?/1`), with or without `--cover`, and locally only with `selective_testing: [local: true]` or `TUIST_TEST_SELECTIVE_TESTING_LOCAL=1` (`TestSelection.selects_here?/2`; `0` wins over the project), unless `--no-selective-testing` or `TUIST_TEST_SELECTIVE_TESTING=0`; it uses the server's shared coverage endpoints with a `mix` build-context block; see the Mix part of `server/docs/coverage-test-selection.md`. Coverage is on with `--cover` or `coverage: [enabled: true]` (`TUIST_TEST_COVERAGE` overrides the project, never an explicit `--cover`; `Coverage.with_configured/3`). Only a run with coverage scoped to tests records evidence: `coverage: [scope: :test]`, which `TUIST_TEST_COVERAGE_SCOPE=run|test` overrides (`Coverage.coverage_scope/2`); unset, it is `:test` when the coverage strategy is configured (even when a run turns selection off) and `:run` otherwise, which reports the run's coverage alone at full concurrency. When selection asked the server, an unset scope is the server's run policy instead: the runs response's `coverage_scope` becomes the run's scope (`TestSelection.coverage_scope/3`; the request sends nothing for it, and an explicit scope wins on the client), so `mix tuist.test` decides evidence and `--max-cases 1` only after selection (`record_evidence/2`). A run that records evidence runs one module at a time: `mix tuist.test` appends `--max-cases 1` and says so; sharding parallelizes it. `Analytics.Evidence` attributes native counters to a test only when it started with no other test running (ETS sequence and running counters around a wrapped `ExUnit.OnExitHandler`); a test reads the counters once, as it ends in its runner, starting from the previous end in that runner. Tests that still overlapped are listed as overlapped, `setup_all` and its `on_exit` go to each test of the module, and what ran before the first test (boot) goes to no scope. Each window's lines are appended to a file in a private temporary directory, never held in memory; `Evidence.write/6` streams the `coverage_evidence` JSON from it and the report carries it as a `TuistEx.HTTP.JSONFile`, which `TuistEx.HTTP` deflates into the body chunk by chunk. Evidence whose uncompressed size is past the server's inline threshold, or past what the report's 50 MB body limit leaves once the coverage is in (the server holds a deflated body's inflated size to it; coverage is decided first, the same way), is written as NDJSON (one scope per line, files by path) and uploaded through `evidence_upload_url` (`Coverage.attach_evidence/5`), lines included; only against a server without that field does evidence past the 50 MB body limit go inline without lines, then get dropped, each with a warning. Don't hold test lines in memory or encode them with the rest of the payload: on large suites that exhausted memory. `Analytics.TestSelection.decide/2` never raises and every failure runs everything with a warning; the unit is the ExUnit test module, with single tests skipped too, and there is no hashing step. `SelectionFilter` applies the skip list by exact identity by replacing `ExUnit.Filters.eval/4` for the VM (`ExUnitPatch`, shared with `Evidence`); do not turn it into `mix test` filters, which can't name one test, or into `only_test_ids`, a run list that drops tests the server hasn't seen. When the module can't be replaced the run warns and runs every test, with no fallback. Quarantine and `@tag :skip` are applied before selection and never counted as skipped by it. Retry children read the skip list from the file `TUIST_EX_RETRY_SELECTION` names and install the filter; shards read the run's skip list, `test_impact_run_id` and the policy's `coverage_scope` from the shard read, and record at that scope unless the run set one itself (`shard_selection/4`).
- Options resolved by `TuistEx.Analytics.Config` mirror `TuistEx.Auth`: env
  overrides beat runtime options beat `Mix.Project.config()[:tuist]`.

- `CertificateTrust` ships the twelve-key eMudhra SPKI policy in the Hex package. HTTP JSON/auth/upload/download and gRPC/Mint REAPI use its TLS options by default. Filter blocked anchors and reject blocked peer/intermediate keys without overriding native hostname, signature, validity or extension failures. Preserve complete `{:bad_cert, reason}` callback failures so OTP can repair alternate/cross-signed paths. Mint can anchor a matching trusted key before OTP's repair branch; do not require its legacy-callback negative to fail. Never mutate the host CA cache or retry failed TLS over plaintext. Keep all real-key fixtures and transport tests inside this package, with no shared-harness dependency.
- Keep dated full-graph performance measurements and limitations in the pull request description, not a committed investigation report. Use the actual locked `server` graph for performance conclusions; distinguish keyed restores, bootstrap compilation, misses, intentional opt-outs and local projects. Keep dependency preparation separate from server compilation, and report host contention and sample counts rather than extrapolating fixture speedups.
- Quokka runs through `mix format`; use `mix format --check-formatted` for checks.
- Use Mimic for mocks. Register copied modules in `test/test_helper.exs`.
- Do not change shared environment variables in tests; use dependency injection
  or pass environment overrides to subprocesses.
- Nothing in the analytics code is found by a global name, so its tests run
  `async: true`: a `CompileReporter` is an unregistered process its caller
  holds; a `CompileProfile` is a handle passed to every function, and only
  `install/2` touches what belongs to the whole VM (the compiler's tracers,
  standard error, and the one profile the tracer writes to); the formatter
  hands a deferred run to its owner as a message; `MachineMetrics` takes what
  it samples as options. Tests give payload builders a fixed environment so
  none of them asks git about the checkout. Keep it that way: a test that
  needs `async: false` is a sign that state leaked somewhere global, and
  `compile_profile_install_test.exs` and `http_test.exs` (which prunes the
  VM's code path) are the places where it is expected.
- `TuistEx.Auth.token/1` tries `TUIST_TOKEN`, then the stored credentials, then
  an OpenID Connect exchange on GitHub Actions, CircleCI, Bitrise, an Amp orb
  (`AMP_ORB`, through `amp orb id-token --audience https://tuist.dev`, the
  audience the command line tool uses), or a supplied `TUIST_OIDC_TOKEN`, so CI
  and connected Amp workspaces need no login step. The explicit workload token
  takes precedence over provider detection, is trimmed, and empty values fail
  without browser fallback. `mix tuist.login` also accepts it outside CI. Fly.io
  callers mint it through the Machine's local socket with audience `tuist`; the
  server enforces an account-configured issuer/JWKS/audience/exact-claims policy granting CI access to all current and future projects in the owning account, with ordinary project ownership checks preventing cross-account access.
  Forward `TUIST_OIDC_ACCOUNT` as `account_handle` (required for custom workload
  providers, optional for built-in CI) and partition automatic-exchange caches
  by server and account, with one replaceable entry per pair. Bind the cached
  value to the identity source and a SHA-256 fingerprint of a supplied token,
  never the raw identity or a per-token persistent-term key. Reject blank supplied
  identities before looking up this cache; changed identities or provider sources
  must exchange again, while an unchanged GitHub session must not mint repeatedly.
  A Fly identity lasts about ten minutes; exchanged sessions last one hour with
  no refresh token, so long-running Machines must mint and log in again.
  The exchanged token is kept in memory for the VM and never
  written to the shared credentials file: a runner that outlives the job would
  otherwise hand it to the next repository's job. Every failure on that path is
  an `{:error, message}`, never a raise, because reporting must stay silent.
- The credentials file is named by host and shared by every Tuist client, so
  `TuistEx.Auth` uses it only for the `origin` (scheme, host, port) it records.
  Files without one are served to any origin, unlike in the CLI, because CLI
  4.220 and earlier record none. Sign-in records it, and so does a refresh over
  HTTPS; never record a cleartext origin on refresh. Reporting to
  another origin of the host asks for a sign-in, never publishes unsigned.
- Validate with `mix format --check-formatted`, `mix compile --warnings-as-errors`,
  `mix test --warnings-as-errors`, `mix hex.build`, and `mix docs --warnings-as-errors`.
- The user guides are the Elixir pages under `server/priv/docs/en/guides/`
  (`install-hex-package.md`, `get-started/elixir-project.md`, and `elixir.md` under
  build insights, test insights, flaky tests and test sharding). A change to
  an option, an environment variable or what a task prints belongs there too,
  and every command on those pages was run before it was written down: run it
  again before you change it.
- After `deps.compile tuist_ex --include-children` on cold workers, explicitly load `deps.loadpaths --no-compile --no-deps-check` before discovering any SDK task in the same Mix process. OS workers do not load the task in the parent; implicit discovery otherwise compiles unrelated dependencies. Fresh-process regressions cover this and prebuilt alias bypass in `dependency_cache_test.exs`.
- Only validated `--no-download` execution opts out of the project's test preparation alias; reuse that option rather than duplicating prepared state or inferring it from forwarded flags. Retry children inherit it via `TUIST_EX_PREPARED_BUILD`. Preload the SDK through `MIX_PATH` so ordinary `mix tuist.test` discovery needs no compilation or `mix do` argument restrictions, then restore the caller's path before running tests. Subprocess environment overrides accept `nil` to remove inherited variables. Warn once when setup actions are skipped, not again in retry children. Automatic download-and-run and ordinary nonsharded runs keep existing alias behavior, including when both no-compile flags are forwarded.
- Project-local compile functions can guard bootstrap work on `--no-compile`; list aliases pass flags only to the last action. A real compile alias and prepared retries are exercised in the fresh-process regression. The server's CI instruments the current shards' uploaded build once in the builder, then puts back the plain persisted build it set aside. Coverage tests verify archive restoration and instrumentation leave the builder's original unchanged; archive tests verify generated NIFs restore on cold workers.
- `mix tuist.test --prepare-only` downloads a shard's uploaded build without starting the app or tests. Run any database setup in a separate process, then `--no-download` uses the prepared build (and fails when the application artifact is absent). Both flags require a shard index and cannot be combined. Keep `MIX_ENV=test` on cold bootstrap commands. `--scheme LABEL` identifies execution variants in the existing test-run scheme field, keeping different environments out of cross-run flakiness comparisons. Flags remain local to the wrapper, never forwarded to `mix test`.
- Dependency caching is enabled with `tuist: [cache: true]`, selecting all structurally supported dependencies by default. Keyword options preserve automatic selection; `dependencies:` optionally restricts it and `exclude:` takes precedence. Absent/false/nil disables caching. Automatic structural selection does not prove hermeticity; additional macro inputs and mandatory side effects remain the user's responsibility. It runs before the wrapped compile. It uses Bazel's shared REAPI ActionCache/CAS, project-scoped token exchange, endpoint discovery and Kura analytics; a verified local snapshot is the fail-open fallback. Honor `TUIST_CACHE_ENDPOINT` ahead of project endpoints and discovery, including operator-selected private plaintext endpoints; only the environment override relaxes the default HTTPS-or-loopback policy. Routing overrides do not affect artifact keys. Transport invariants live in [lib/tuist_ex/cache/reapi/AGENTS.md](lib/tuist_ex/cache/reapi/AGENTS.md). Use `mix tuist.setup --project account/project` for setup. It installs a project-local `compile/1` bootstrap and the `tuist.test` alias, and migrates the earlier list, evaluation and guarded-function bootstraps. The bootstrap passes `deps.compile` only the SDK subtree dependencies that are not ok or are local: `deps.compile` has no staleness check, and rebuilding fetched rebar dependencies runs `will_recompile`, which makes Mix recheck the project's compile configuration and can recompile all of it. Setup also preserves other aliases/options and standard Phoenix test preparation, and refuses unsupported custom actions or source shapes. Dynamic alias expressions must retain environment-specific test preparation rather than capturing setup's current environment. The source editor uses AST token locations, preserves comments, formats/validates before writing, and atomically replaces regular files while retaining permissions. No SDK function capture or evaluation snippet belongs in the quick-start. External SDK function captures are not cold-safe: OS workers do not load SDK modules in the parent. `compile.exs` remains packaged only for compatibility with the earlier evaluation alias; setup migrates that exact form without executing it. Use this alias to compile Tuist and its transport dependencies before other dependencies. The wrapper re-enables Mix's `deps.loadpaths` and `loadpaths` after cache preparation, preserving checks and local-chain compilation. Finish normal dependency loading before installing the application compiler tracer, and restore pre-existing code paths before reporter cleanup on both success and failure. Unselected fetched dependencies compile in batches. Transport channels own their process flags/links in supervised workers, not the compiler process. `upload: false` disables remote publication but is not an authorization boundary; cache writers remain trusted code producers. `DependencyCache` keeps compiler failures outside fail-open cache boundaries. Artifact/input invariants live in [lib/tuist_ex/cache/AGENTS.md](lib/tuist_ex/cache/AGENTS.md). The compile reporter emits dependency observations even for cache-only builds, but leaves ordinary idle builds unreported. Shared package setup belongs in `server/priv/docs/en/guides/get-started/elixir-project.md`; cache/build/test feature guides link back instead of duplicating aliases. The cache usage guide is `server/priv/docs/en/guides/features/cache/elixir.md`; input, portability and protocol details belong in `elixir-advanced.md` alongside it.
- Deterministic key serialization is not deterministic compiler output. Document optional `ERL_COMPILER_OPTIONS=[deterministic]` before SDK bootstrap and every seed/consumer build, including its compile-info/coverage tooling tradeoffs and preserving existing options. Never silently change it in the SDK, strip upstream BEAM metadata or present deterministic-mode benchmark results as defaults. Keep a cold three-worker bootstrap regression whose consumer key includes the SDK's transport BEAMs. Pin its Mint dependency to the supported minimum (1.12.0, which carries the HTTP/1 and HTTP/2 security fixes) rather than allowing a newer release to hide generator regressions, and compare raw frame BEAMs after opposite atom-preload orders. The Mint minimum fixes its map-based generators only, not all bootstrap/compiler nondeterminism.
- Cold sharding build jobs must enter through the generated compile alias with `MIX_ENV=test mix compile` before invoking `mix tuist.test.build`. Discovering an unloaded SDK task can compile dependencies before caching starts. Bootstrap regression tests cover both the ordinary alias and the legacy script in fresh test-environment VMs with parallel dependency compilation, and require a snapshot to be published and restored after deleting `_build`. The ordinary-alias test then discovers `tuist.test.build` in another process and verifies that it does not compile the cached dependency again; the legacy variant retains plain `mix compile` coverage.
- Cache key input modeling traverses structs as maps without requiring `Enumerable`. Model regex configuration by source and options, not its compiled pattern, which can contain VM-local references on OTP 29. Other opaque runtime values still bypass caching. Keep cross-VM restore and regex source/options invalidation covered in `dependency_cache_test.exs`.
- Mix task entry points and safe project setup: see [lib/mix/tasks/AGENTS.md](lib/mix/tasks/AGENTS.md).
- Releases use the `tuist-ex` conventional commit scope and `tuist-ex@` tags.
  See `.github/workflows/tuist-ex-release.yml` and the shared release component registry.
