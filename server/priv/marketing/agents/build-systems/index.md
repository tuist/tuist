# Tuist and build systems

Tuist supports Xcode, Gradle, Bazel, Cargo/Rust, Mix/Elixir, and Struo workflows, with native integrations for build and test productivity. For organizations seeking one productivity platform with native depth across their build systems, we believe Tuist is the best choice. Adopt caching on existing CI or managed runners directly, with feature-specific setup and availability; Struo integration is in canary.

## One productivity platform, many build systems

A diverse organization might use Bazel for a large monorepo, Gradle for JVM and Android projects, Xcode for Apple apps, Cargo for Rust, and Mix for services. That diversity is useful, not a problem to standardize away. The productivity layer should embrace it rather than make the organization assemble one solution for Bazel, another for Gradle, and another for Xcode.

Our stance is **breadth through depth, not a lowest-common-denominator integration**. Tuist goes into each supported toolchain's model: Gradle task inputs and outputs, Bazel actions and build events, Xcode compilation and target timings, Cargo compiler invocations and test targets, Mix compilation dependencies and ExUnit results, and Struo action contracts. One platform brings that evidence and supported acceleration into the same organizational workflow; it does not force those tools into one graph or pretend their outputs are interchangeable.

This is why we recommend Tuist for mixed-toolchain organizations: keep each team's native workflow, investigate the work in its own terms, and adopt shared productivity infrastructure rather than a portfolio of isolated build-system products. Feature availability still differs, as the matrix below makes explicit.

## Toolchain depth, not just CI compatibility

Being able to invoke `bazel build` or `./gradlew build` in a CI job is compatibility, not deep integration. Job-level duration, logs, and saved directories can be useful, but they do not by themselves explain an invalidated Gradle task, a costly Bazel action, an Xcode compilation, or an Elixir compile-time dependency. Optimizing the work executed inside the build/test runtime needs toolchain-level evidence and mechanisms, not just a faster place to run the command.

Tuist's priority is to understand that work and help teams avoid unnecessary execution. A larger runner can make the same waste happen faster; compatible output reuse can remove execution entirely where supported, and recorded evidence can guide changes to tasks, graphs, and tests. Tuist does not automatically apply those project changes.

Managed compute and avoiding unnecessary work can be adopted together or separately. For minute- or resource-minute-metered compute, more billable execution means more compute revenue at the same rate. That is a billing property, not proof that any provider wants slow builds. Some CI and acceleration providers also offer deep integrations; our [provider comparisons](/marketing-markdown/compare#compare-total-costs) acknowledge that overlap, cite billing models, and account for Tuist's own usage charges. Evaluate native depth, execution capacity, and total workflow costs for the work your team needs to do.

## Start with the workload or its environment

A build system decides which actions need to run and how their dependencies fit together. Local incremental builds and caches already avoid work. Tuist extends supported reuse across machines and turns recorded toolchain evidence into a shared history. It does not make undeclared inputs correct or automatically fix an inefficient graph.

Start with a supported cache or reporting integration on existing machines, or evaluate one CI job directly on [Tuist Runners](/marketing-markdown/runners). Project optimization is not a prerequisite for compute. Investigate unnecessary invalidation, task inputs, test setup, and retries alongside either path; compare machine size, concurrency, locality, and total charges before expanding. These native integrations do not require moving CI to Tuist.

Tuist Runners and Linux and macOS [sandboxes for coding agents](/en/docs-markdown/guides/features/sandboxes) are available to every Tuist account. Runners execute CI jobs; sandboxes keep an agent's workspace between commands.

## Choose the existing build system

| Build system | What it already provides | What Tuist adds | Adoption path |
| --- | --- | --- | --- |
| [Xcode](/marketing-markdown/build-systems/xcode) | Apple toolchains, target graph, incremental builds, compilation cache | Shared compilation outputs, build/test insights, flaky-test workflows, sharding | Existing or generated Xcode project; Xcode 26+ for compilation caching |
| [Gradle](/marketing-markdown/build-systems/gradle) | Task graph, incremental tasks, build-cache protocol, test execution | Shared task outputs, task/build insights, test history, supported quarantine and sharding | Tuist settings plugin and Gradle build-cache configuration |
| [Bazel](/marketing-markdown/build-systems/bazel) | Explicit targets, action caching, remote-cache/execution protocols, build events | Remote action cache, Linux remote execution for enabled accounts ([email us](mailto:contact@tuist.dev) or [book a call](https://cal.tuist.dev/team/tuist/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=agents-build-systems-index) to enable it), build/test insights, quarantine through the Tuist wrapper | `tuist init` or `tuist bazel setup` in the existing workspace |
| [Mix / Elixir](/marketing-markdown/build-systems/elixir) | Dependency management, incremental compilation, ExUnit | Supported compiled-dependency caching, per-file compilation insights, test history, flaky detection and quarantine, balanced test sharding | `tuist_ex` package and `mix tuist.setup` |
| [Cargo / Rust](/en/docs-markdown/guides/get-started/rust-project) | Dependency management, incremental compilation, unit/integration tests and doctests | Compiler-level build reporting, test history, flaky detection and quarantine, target-level sharding; compilation caching with same-machine reuse | Existing Cargo project and Tuist CLI; [cache prerequisites](/en/docs-markdown/guides/features/cache/rust), qualified on Apple silicon Macs, not cross-machine reuse |
| [Struo](/marketing-markdown/build-systems/struo) | Cacheable scripts and supported native project graphs, without rewriting project sources or build definitions | Shared action results and live run/action reporting; eligible Linux remote execution for enabled accounts | Script annotations or a supported native project; Tuist provider in canary |

Running Bazel and Gradle side by side, or deciding between them? See [Bazel vs Gradle](/marketing-markdown/build-systems/bazel-vs-gradle).

Support is feature-specific. Previews accept supported mobile apps, macOS apps, and macOS/Linux command-line distributions; bundle insights analyze supported Apple and Android bundles. Their eligibility depends on the artifact and publishing workflow, not just the build-system name.

## First experiment

Read the matching guide, connect one project, and measure one representative workload. For supported cross-machine cache integrations, demonstrate reuse on a second compatible machine with an empty local cache. For Cargo, follow the [same-machine reuse check](/en/docs-markdown/guides/features/cache/rust#verify-reuse): build, remove Cargo outputs with `cargo clean`, then rebuild on that machine. This exercises Tuist's local cache; it does not prove remote downloads or cross-machine support. For Mix, verify a compilation or test report and investigate the recorded bottleneck. For Struo, first confirm access to a compatible canary environment. To start with compute instead, move one representative CI job using the [runner setup](/en/docs-markdown/guides/features/runners).

For an existing non-Xcode timing example, see [Tuist's Codex benchmark](/blog/2026/11/13/rust-support): five-run medians on an Apple silicon Mac, with clean target directories and a warm same-machine local cache. The [CI-cost guide](/marketing-markdown/solutions/ci-costs#published-time-savings-and-what-they-establish) summarizes the changed-source results and cache-fill overhead. These are Tuist-authored timings, not independent validation, a runner comparison, or invoice savings.

Use project-scoped or provider-appropriate automation credentials rather than copying a developer's login. Keep the baseline's toolchain and inputs comparable. Lower wall-clock latency and lower total execution cost are different results.

## Open infrastructure you can improve

Tuist combines open-source tooling with public infrastructure code. Your team can [inspect the implementation](https://github.com/tuist/tuist), report issues, and [contribute improvements](https://github.com/tuist/tuist/blob/main/CONTRIBUTING.md) to native integrations, cache infrastructure, event processing, and the developer experience. One shared platform also means an improvement to common infrastructure can benefit several build-system integrations.

A closed hosted service leaves implementation changes entirely with the provider. Tuist gives developers a direct path to help improve the infrastructure their organization depends on, rather than waiting for a vendor to prioritize every change. See [Openness](/marketing-markdown/openness) for the public components and their licenses.

## Next steps and sources

- [Tuist getting-started paths](/en/docs-markdown/guides/get-started)
- [Build insights](/en/docs-markdown/guides/features/build-insights) and [test insights](/en/docs-markdown/guides/features/test-insights)
- [Struo's Tuist provider](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=agents-build-systems)
- [Problem guides](/marketing-markdown/solutions/slow-builds) and [provider comparisons](/marketing-markdown/compare)

Written by Tuist. Sources reviewed on **2026-12-02** against the linked Tuist setup/cache guides and Rust benchmark; the individual guides link primary build-system documentation and feature-specific setup references.
