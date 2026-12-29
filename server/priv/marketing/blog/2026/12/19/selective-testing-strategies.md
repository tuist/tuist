---
title: "Picking a selective testing strategy"
category: "learn"
tags: ["testing", "ci", "selective testing", "test impact analysis", "regression test selection", "predictive test selection", "test selection", "coverage"]
excerpt: "How teams decide which tests a change needs, from path rules and dependency graphs to coverage-based test impact analysis and predictive test selection, and when we'd use each."
author: pepicrft
cta_title: "Run fewer tests on each push."
live: true
---

We spend a lot of time thinking about how teams can stop wasting compute. We started with caching, so nobody would build the same thing twice. Making the cache fast took us down to bare metal, to the machines and the network between them. Along the way we kept seeing the same waste, in our customers' pipelines and in our own: tests that ran on every change even though the change couldn't affect them. In our own CI, a typical unit test run went from more than 5,000 tests to about 450 once we started skipping them. Getting there meant knowing which tests are connected to the code a change touches, whether they're unit tests or end-to-end tests.

People call this selective testing, test impact analysis, regression test selection (the name you'll find in research papers), or running only the affected tests. The names blur together, and so do the approaches behind them. We've been confused ourselves, and it gets worse every time a tool launches and calls its approach "smart", a word that says nothing about what evidence the tool looks at or what it can miss. Our [post about coverage-based test selection](/blog/2026/12/17/test-selection) gave each approach a sentence or two. This one goes through seven of them in depth: rules, dependency graphs, static analysis, file-access tracing, code coverage, predictive test selection, and time budgets. For each, we explain how it decides, what it needs from your project, where it goes wrong, and when we'd use it. At the end we look at how teams combine them.

## What every strategy is trying to answer

Every strategy ends up doing the same thing. It looks at what changed and hands the tool that runs your tests, like [Gradle](https://gradle.org/), [pytest](https://pytest.org/), [`mix test`](https://hexdocs.pm/mix/Mix.Tasks.Test.html), or `xcodebuild`, a list of tests to run or skip. Usually that list goes in when you invoke the tool, through filters like Gradle's `--tests` and pytest's `-k`, or the file paths you pass to `mix test`. Skipping tests while the suite is already running is also possible, but only when the tool lets you plug into it, as pytest plugins and JUnit extensions do. Where the strategies differ is in how they get from the changed files to that list. We compare them along four dimensions:

- **Source**: where the mapping comes from. People can declare it, as with path rules. A tool can read it from the code, as with a dependency graph or an import graph. It can be observed by running the tests and recording what they touch. Or a model can predict it from past results.
- **State**: whether the strategy needs data from earlier runs. Some work from the code as it is now: give them the diff and they answer. Others only work with data recorded before, like coverage maps, file traces, hashes of what already passed, or test history. That data has to be collected, stored, kept fresh, and reached from CI, and it's missing on a project's first run.
- **Granularity**: the smallest thing it can skip. A whole job, a module, a test file, a command, or a single test. The finer it goes, the fewer tests you run for a small change.
- **Guarantee**: what a skip promises. A strategy that follows the code skips a test because the change can't reach it, as far as its evidence can see. A strategy that predicts skips a test because it's unlikely to fail. The first can be wrong where its evidence has gaps. The second is a bet by design.

The seven strategies below follow the first dimension, source. We start with mappings people write by hand, move on to the ones tools read from the code, then to the ones observed by running the tests, and end with the ones a model predicts. Further down the list, strategies lean more on recorded state, and the last two give up the guarantee in exchange for skipping more.

## 1. Rule-based selection

Most teams start with rules. Someone adds a path filter to the CI config so that a pull request touching only docs doesn't run the tests, or moves the end-to-end suite to a nightly job because it's too slow to run on every push. These pile up, and over time the CI config turns into a hand-written list of which changes need which tests. The same idea shows up inside the test code as tags, like [pytest markers](https://docs.pytest.org/en/stable/how-to/mark.html), [JUnit tags](https://docs.junit.org/current/writing-tests/tagging-and-filtering.html), or [ExUnit's `@tag`](https://hexdocs.pm/ex_unit/ExUnit.Case.html#module-tags), where you run the smoke tests on pull requests and everything else on `main`. Some teams go by names instead and run the test file named after each changed file, which works until a test uses a file it isn't named after.

<.live_component module={TuistWeb.Marketing.Components.Posts.SelectiveTesting.StrategyScene} id="strategy-scene-rules" strategy="rules" />

Rules are easy to read and cost nothing to compute. When a job doesn't run, anyone can open the CI config and see why. They also capture knowledge no tool can infer. You know that a flow depends on a third-party service that breaks in ways no unit test sees, or that a particular config file is read by tests across the whole codebase.

The weakness is that rules don't notice when the code changes underneath them. A module moves to a new directory, a new dependency crosses a boundary someone assumed was clean, and the rule keeps skipping tests that now matter. Rules also tend to be coarse. People write them for the cases they thought of, so they're precise there and conservative or wrong everywhere else. And since the person who wrote them often moves on, older CI configurations tend to carry rules nobody dares to delete.

> [!TIP] When to use rules
> Use rules for the changes you can classify with confidence and that a tool would struggle with: documentation, CI configuration, release tooling, scheduling slow suites at night. Keep them few, and treat them as an outer filter on top of a strategy that follows the code. If your rule set has grown to dozens of path filters that try to mirror your module structure, you're maintaining a dependency graph by hand, and the next strategy will do it better.

## 2. Graph-based selection

Graph-based selection usually starts from `git diff`. It works out which modules the changed files belong to, follows the dependency graph to every module that depends on them, and runs the tests of only those modules. Bazel users do this with [`bazel query 'rdeps(...)'`](https://bazel.build/query/language), [Nx](https://nx.dev/docs/features/ci-features/affected) and [Turborepo](https://turborepo.dev/) call it "affected", and in the Xcode world [XcodeSelectiveTesting](https://github.com/mikeger/XcodeSelectiveTesting) walks the target graph and turns off the test targets the change can't reach. Tuist does it for [generated Xcode projects](/en/docs/guides/features/selective-testing/generated-xcode-project) without the diff: it hashes each target together with everything it depends on and skips test targets whose hash already passed.

<.live_component module={TuistWeb.Marketing.Components.Posts.SelectiveTesting.StrategyScene} id="strategy-scene-graph" strategy="graph" />

The graph is the build system's own view of the code, so it doesn't drift the way rules do. If module A doesn't depend on module B, a change in B can't change what A compiles to, and skipping A's tests is safe as far as compiled code goes. It's also cheap: you compute it from the project structure without running anything, so it works on the very first pull request. Build systems that cache test results, like [Bazel](https://bazel.build/remote/caching) and [Gradle](https://docs.gradle.org/current/userguide/build_cache.html), apply the same idea from the other direction: if nothing a test target depends on changed, they reuse its last result instead of running it.

**Its precision is exactly as fine as your modules.** In a codebase of fifty small, focused modules, a typical change touches a handful and the graph skips most of the suite. In a codebase with one big app target and a few helpers, nearly every change lands in the big target and everything runs. And changes to a module near the root of the graph, like a shared utilities or networking module, fan out to almost everything, even when the edit was a one-line fix in a function only two tests call. **The shape of your project graph matters here: the same modularization that makes remote caching and remote execution effective is what makes test selection precise.**

There are blind spots too. The graph knows about compile-time dependencies. It doesn't know about a test that reads a JSON fixture, a resource loaded by name at runtime, or two services that talk over HTTP. Good implementations let you declare those extra inputs, but someone has to remember to.

> [!TIP] When to use graph-based selection
> Use graph-based selection when your toolchain gives you a module graph and your code is split along it: Bazel, Gradle multi-project builds, [Cargo workspaces](https://doc.rust-lang.org/cargo/reference/workspaces.html) with many crates, Nx or Turborepo monorepos, generated Xcode projects. It's the most predictable strategy and the best place to start if those conditions hold. It's also a reason to keep investing in modularization: every module you split out makes the graph more precise. If your code is mostly one large module, the graph will tell you to run everything, and you should look further down this list.

## 3. Static analysis

Static analysis follows the same idea as the graph, one level down. Instead of the modules your build system declares, it reads the source itself: which files import which, which classes reference which, sometimes which functions call which. A test that never reaches the changed file through that web of references is skipped. JavaScript developers know it from [Jest](https://jestjs.io/docs/cli#--findrelatedtests-spaceseparatedlistofsourcefiles)'s `--findRelatedTests` and [Vitest](https://vitest.dev/guide/cli#changed)'s `--changed`, which walk the import graph from the changed files to the test files that load them. In the Java world, research tools like [STARTS](https://github.com/TestingResearchIllinois/starts) do the same at the class level.

<.live_component module={TuistWeb.Marketing.Components.Posts.SelectiveTesting.StrategyScene} id="strategy-scene-static-analysis" strategy="static-analysis" />

Because it works below the module, it's more precise than the graph. A one-line change in a big module runs only the test files that can reach that file. Like the graph, it reads the code as it is now, so there's no map to keep fresh and no earlier run to depend on.

Its blind spot is everything the source doesn't spell out. Reflection, dependency injection containers, dynamic dispatch, code loaded by name, Objective-C runtime tricks, Elixir behaviours resolved from configuration, and metaprogramming can all connect a test to code without a reference a parser can follow. When that happens, static analysis skips a test that should have run. Going finer doesn't fix it either: [a study of static selection on 22 Java projects](https://dl.acm.org/doi/10.1145/2950290.2950361) found that following classes saved about as much time as dynamic approaches but was occasionally unsafe, while following individual method calls saved little and was unsafe more often.

> [!TIP] When to use static analysis
> Use static analysis when your language keeps dependencies explicit in the source, like JavaScript and TypeScript with ES module imports, and your modules are too coarse for the graph to help. It's a good fit when you can't afford full runs to feed coverage, or as the first step on a project that has none yet. The more your code relies on runtime wiring, the more you should back it with coverage or rules for the parts the parser can't see.

## 4. File-access tracing

File-access tracing doesn't ask the build system for a graph. It watches what happens. While a command runs, a tracer intercepts the file system calls and records every file it read. The next time, if none of those files changed, the command's result can be reused, and if one did, the command runs again. Build caches that work on arbitrary commands, and tools built on tracers like [`fsatrace`](https://github.com/jacereda/fsatrace), rely on this.

<.live_component module={TuistWeb.Marketing.Components.Posts.SelectiveTesting.StrategyScene} id="strategy-scene-file-tracing" strategy="file-tracing" />

Tracing catches inputs nobody declared. The JSON fixture, the config file loaded at startup, the shell script a test calls: if the command read it, the trace has it. That makes tracing useful in codebases without a clean module graph, or where the graph misses a lot of runtime inputs.

This is also the strategy we've seen pitched as solving test selection without any setup, often bundled with CI compute. Recording what a command reads usually means hooking into the kernel with [eBPF](https://ebpf.io/), which needs root on the machine. GitHub's hosted Linux runners give you that, which is how [land](https://useland.dev/)'s [GitHub Action](https://github.com/Ataraxy-Labs/land-action) records every file each test command reads and skips the commands whose files didn't change. Shared container runners often don't, so a provider that owns the machines can offer tracing with nothing to install. What the pitch leaves out is granularity.

Tracing tells you what a command touched, so the command is the smallest thing it can skip. If each module's tests run as their own command, that's a decent mapping, roughly as precise as the graph and better at runtime inputs. But many suites run as one command: a single `cargo test --workspace`, `mix test`, or `xcodebuild test`. From outside, all you learn is that one twenty-minute command read eight thousand files, and a change to any of them runs the whole thing again. Tools get around this by cutting the suite into smaller commands. land can turn one pytest, Vitest, or Jest invocation into one command per test file, and `go test ./...` into one per package. Stripe went further and [traces inside the test process](https://stripe.dev/blog/selective-test-execution-at-stripe-fast-ci-for-a-50m-line-ruby-monorepo): a library loaded with `LD_PRELOAD` ties every file a test opens to that test, which brings tracing down to single tests while still catching fixtures and config files. Tracing also tends to be noisy: a command that reads a timestamp, a cache directory, or a lock file can look changed on every run unless you teach the tracer to ignore those paths.

> [!TIP] When to use file-access tracing
> Use file-access tracing when your tests already run as many small, independent commands, or when you can split them that way without much pain, and when undeclared runtime inputs are what keep breaking your other strategies. It pairs well with a command-level cache. If your whole suite runs through one invocation and you can't split it or trace inside it, tracing gives you an all-or-nothing decision, and you need something that sees inside the test run.

## 5. Coverage-based test impact analysis

Coverage-based selection does see inside the test run. Most test tools can report which lines of code ran during the tests. Collect that for each test instead of for the whole run, and you get a map from every source file to the individual tests that executed it, whichever module they live in. When a change comes in, you look up the changed files and run only the tests the map ties to them, plus any tests the map hasn't seen yet. It's the strategy from [our previous post](/blog/2026/12/17/test-selection), and we built it because it works no matter how the codebase is organized. A lighter-weight version records only which files or classes each test loaded rather than which lines it ran, which is how tools like [Ekstazi](https://github.com/gliga/ekstazi) for Java and [pytest-testmon](https://www.testmon.org/) for Python work. It's cheaper to collect and a little less precise, and it sits halfway between tracing a command and full per-test coverage.

<.live_component module={TuistWeb.Marketing.Components.Posts.SelectiveTesting.StrategyScene} id="strategy-scene-coverage" strategy="coverage" />

Its precision is the best of the strategies that follow the code. A one-line change in a shared module runs the few tests that actually exercised that file, instead of every test in every module downstream. The drop from 5,000 tests to 450 in our CI came from coverage, on top of what module hashing already skipped. It also works where the graph has nothing to offer: a single large app target, an Elixir application, a Rust crate with all its tests in one place.

It comes with requirements, though. Per-test coverage adds overhead to the run that records it, so you need full runs, typically on `main`, to keep the map fresh, and pull requests select against the map from the latest one. Coverage also only sees code that executes. It misses changes that alter behavior without being "run": a dependency bump, a build setting, a fixture file a test reads, a translation catalog, a database migration. A careful implementation treats those inputs as "run everything" or lets tests declare them, which is what we do for the common cases on each toolchain. And it can be misled by code that runs differently on different inputs: if a test took one branch of a function during the recorded run, the map still ties it to the whole file, so file-level coverage errs on the side of running a test, which is the safe direction.

> [!TIP] When to use coverage-based selection
> Use coverage-based selection when your modules are too coarse for the graph to skip much, when your suite runs through one command, or when you've already squeezed what you can out of the graph and want to go further inside the modules you changed. It fits best where you can afford a full run on `main` after each merge and where most tests exercise code rather than external systems. Because it skips single tests, it pays off most in suites with slow tests, where each skipped test buys back more than recording coverage costs. For end-to-end tests that hit a server running in another process, coverage of the test process says little about what the server ran, and you'll want rules or a separate mapping for those. Tests that start the server inside the test process, like Go's [`httptest`](https://pkg.go.dev/net/http/httptest) or Phoenix's [`ConnTest`](https://hexdocs.pm/phoenix/Phoenix.ConnTest.html), don't have this problem: the server's code runs where coverage is recorded.

## 6. Predictive test selection

Predictive test selection, also called history-based selection, looks at a different kind of evidence: what happened before. It trains a machine learning model on past test results to predict which tests are likely to fail for a given change, from signals like how often the changed files were edited recently, how far each test sits from the change in the build graph, and how often each test failed recently. Then it runs the tests most likely to catch something and skips the rest. Meta [published a paper](https://arxiv.org/abs/1810.05286) on doing this in its monorepo: the model halved the infrastructure cost of testing changes while still reporting over 99.9% of faulty changes to developers. Gradle's [Develocity](https://develocity.ai/product/predictive-test-selection/) and several other commercial tools offer it.

<.live_component module={TuistWeb.Marketing.Components.Posts.SelectiveTesting.StrategyScene} id="strategy-scene-predictive" strategy="predictive" />

It can skip a lot. Because it doesn't need to prove a test is unaffected, only that it's unlikely to fail, it can drop tests that every code-following strategy would run, including tests in modules downstream of the change that have never once caught a regression from changes like it. It also works regardless of language, toolchain, or how tests are organized, since all it needs is results.

The same property makes it risky. A test gets skipped because similar changes didn't break it in the past, which says nothing about whether this change can reach it. A good model makes good bets most of the time and still misses some. It also needs a lot of history to learn from, and specifically a lot of failures. A team with a few hundred runs a week and a healthy suite doesn't produce enough failures to train on. And it can be skewed by flaky tests: a test that fails randomly looks like a test that catches bugs.

> [!TIP] When to use predictive test selection
> Use predictive test selection when you have a large suite, many changes a day, and a full run somewhere else that catches what it misses, so an escaped regression costs a later signal and not a broken release. It also works well as a way to order tests rather than skip them: run the tests most likely to fail first, so a failing pull request finds out in two minutes instead of twenty, while the rest of the suite still runs.

## 7. Time-budget selection

Every strategy so far asks which tests a change could affect. Time-budget selection asks a different question: given ten minutes, which tests are worth running? You set the budget, either as a duration or as a share of the suite, and the tool ranks tests by how likely they are to catch a problem with this change, usually with a history-based model, and fills the budget from the top. Launchable, now [CloudBees Smart Tests](https://www.cloudbees.com/capabilities/cloudbees-smart-tests), built its product around this kind of subsetting, and it's how many teams first put a predictive model to work.

<.live_component module={TuistWeb.Marketing.Components.Posts.SelectiveTesting.StrategyScene} id="strategy-scene-time-budget" strategy="time-budget" />

The appeal is that CI time becomes something you choose. Pull requests get a fast, predictable check, and the cost of a run no longer depends on how far a change fans out. For a team whose suite takes an hour, a budget of ten minutes that catches most failures feels different from a selection that's sometimes three minutes and sometimes the full hour.

The price is that the budget doesn't know what it left out. A change to a shared module might affect 2,000 tests, and a ten-minute budget will run a few hundred of them and skip the rest, whether or not they were safe to skip. It also inherits every weakness of the model behind the ranking: it needs history, it's skewed by flaky tests, and it's a bet. Unlike the code-following strategies, it will skip tests a change definitely reaches, so the full run that backs it matters even more.

> [!TIP] When to use time-budget selection
> Use time-budget selection for the pull request stage of a large, slow suite where a fast signal matters more than a complete one, and where the full suite runs before anything ships, after the merge or before a release. It also works well on top of the code-following strategies: let the graph or coverage decide which tests could be affected, and when that set is still too big, let the budget decide which of them to run first or at all.

## Combining strategies

If you've read this far, you've probably noticed that no strategy wins everywhere. Each one sees some things and misses others, so be skeptical when someone sells you test selection that just works on any codebase. Ask what evidence it uses and what it can miss. The teams that get the most out of selection stack strategies so each covers another's blind spot. A combination we see working well looks like this:

1. Rules handle the changes you can classify with certainty: documentation-only changes skip tests, and changes to the lock file, toolchain version, or CI configuration run everything.
2. The dependency graph, where you have one, rules out the modules the change can't reach. It's cheap and safe, and it shrinks what the next step has to look at.
3. Coverage narrows the remaining modules to the tests that executed the changed files. Where you can't collect it, static analysis can play the same role.
4. A predictive model orders what's left so the likeliest failures report first, and a time budget caps it when even that set is too slow for a pull request.
5. A full run on `main` after each merge catches anything the layers above missed and keeps the coverage map current.

Whatever you combine, keep two things in place. First, a full run somewhere. Every strategy except running everything can be wrong, and the full run is how you find out before a release does. The riskier the strategy, the more this matters. [A study of millions of test results from Google Chrome and a Google project](https://link.springer.com/article/10.1007/s10664-024-10589-8) tried a history-based technique, which picks tests from how they failed in past builds: it cut feedback time by up to 96% but missed up to 55% of failures, while running everything on batches of commits and bisecting the failures missed none. Strategies that follow the code miss far less, but they still miss what their evidence can't see. Second, visibility into why a test was skipped. When something slips through, you want to see which rule, graph edge, or coverage record made the decision, so you can fix the strategy along with the bug.

## How to choose

The table puts the seven strategies side by side on the four dimensions.

| Strategy | Source | State | Granularity | Guarantee |
| --- | --- | --- | --- | --- |
| Rules | Declared | None | Varies | Only while rules match the code |
| Dependency graph | Read from build | Optional | Module | For compiled code |
| Static analysis | Read from source | None | Test file | Except runtime wiring |
| File-access tracing | Observed | Traces | Command | For files it traced |
| Code coverage | Observed | Coverage map | Test | For code that ran |
| Predictive selection | Predicted | Test history | Test | No, it's a bet |
| Time budget | Predicted | Test history | Test | No, the budget cuts |

The graph needs no state when you diff against a base branch. Tools that skip targets whose hash already passed, like Tuist's module hashing and Bazel's test cache, have to remember those results.

If you don't know where to start, look at how your code is built. Many small modules with declared dependencies point to the graph. One big module, or a suite that runs as a single command, points to coverage. Add a handful of rules for the changes you can classify by hand, and only reach for a model or a time budget once the suite is too big for the rest.

## What's next

Two newer ideas are worth watching. The first is language models. Instead of learning from past failures like the predictive models above, they read the diff alongside the test code and names and suggest which tests a change is likely to touch, the way a reviewer would. That lets them pick up connections no parser or coverage map sees, like a test that checks the copy a change just rewrote. It's early: there's little public evidence of how often they miss, and their answers can vary between runs, which is a hard property to build CI on. For now, we see them as one more signal to combine with the others, and we're exploring where they fit.

The second is replacing some tests with proofs. Tools like [Lean](https://lean-lang.org/) and [Dafny](https://dafny.org/) check that code meets a specification for every input, where a test checks only the inputs it tries, and models are getting better at writing those proofs. It won't make the selection question go away. A proof is checked against the code and the specification it was written for, so when either changes, the proof has to be checked again, and checking can be slower than running the tests it replaced. Lean already handles this the way a build system does. [Lake](https://lean-lang.org/doc/reference/latest/Build-Tools-and-Distribution/Lake), its build tool, builds a graph from each module's imports, hashes every module's inputs, and rechecks only the modules whose own source or imports changed, which is graph-based selection applied to proofs.

At Tuist, we're working on getting the primitives right at the platform level: recording what each test touched, storing it, and turning a change into a decision about what to run, with a record of why. Any toolchain should be able to build on them, including the custom ones teams write in-house. Today, Tuist selects by module hash for generated Xcode projects and by coverage for Gradle, Elixir, Rust, Xcode, and [Struo](/en/docs/guides/features/test-insights/struo), and every selection shows which tests ran, which were skipped, and why. Our own integrations go through the same [public API](/api/docs) you can use to upload what your tests touched and declare inputs coverage can't see, and we're designing the pieces that will let you plug your own rules into the same decision.

If your team has built its own selection logic, we'd love to learn what it captures that the strategies above don't. [Let's jump on a call](https://cal.tuist.dev/team/tuist/tuist).
