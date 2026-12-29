---
{
  "title": "Module cache",
  "titleTemplate": ":title · Cache · Features · Guides · Tuist",
  "description": "Cache compiled binaries and share them across your team with Tuist Module Cache."
}
---

# Module cache {#module-cache}

> [!IMPORTANT]
> **Requirements**
>
> - A <.localized_link href="/guides/features/projects">generated project</.localized_link>. The module cache reads the project graph Tuist keeps behind `Project.swift` to hash targets and substitute their binaries.

Tuist Module Cache provides a powerful way to optimize build times by caching your modules as binaries (`.xcframework`s) and sharing them across different environments. This capability allows you to leverage previously generated binaries, reducing the need for repeated compilation and speeding up the development process. To find out which part of a slow build the cache removes, see [Slow builds](https://tuist.dev/solutions/slow-builds).

> [!TIP]
> **Combine with the Xcode cache**
>
> The module cache and the <.localized_link href="/guides/features/cache/xcode-cache">Xcode cache</.localized_link> are complementary because they work at different granularity levels. The module cache replaces whole modules with prebuilt `.xcframework`s before the build runs, while the Xcode cache reuses compilation outputs during the build.
>
> Compilation cache settings aren't part of module cache hashes, so turning the Xcode cache on or off keeps the binaries you already warmed. On Xcode 27 and later, the prefix mapping settings that come with it are hashed. See <.localized_link href="/guides/features/cache/xcode-cache#module-cache-hashes">module cache hashes</.localized_link>.

## Warming {#warming}

Tuist efficiently <.localized_link href="/guides/features/projects/hashing">utilizes hashes</.localized_link> for each target in the dependency graph to detect changes. Utilizing this data, it builds and assigns unique identifiers to binaries derived from these targets. At the time of graph generation, Tuist then seamlessly substitutes the original targets with their corresponding binary versions.

This operation, known as *"warming,"* produces binaries for local use or for sharing with teammates and CI environments via Tuist. The process of warming the cache is straightforward and can be initiated with a simple command:

```bash
tuist cache
```

The command re-uses binaries to speed up the process.

If a binary fails to upload, the command still uploads the rest, then exits with a non-zero status and lists the targets that weren't uploaded. Run `tuist cache` again to retry: it checks the binaries it finds in the local cache and uploads the ones the remote cache doesn't have, so you don't need to clean the local cache first. Pass `--no-upload` to only store binaries in the local cache.

### Using an xcodebuild wrapper {#xcodebuild-wrapper}

If your app build uses a wrapper to select a custom toolchain, set `TUIST_XCODEBUILD_PATH` to the absolute path of the same executable when warming the cache:

```bash
TUIST_XCODEBUILD_PATH="$PWD/scripts/custom xcodebuild" tuist cache
```

Tuist runs the wrapper directly. Forward all arguments to `xcodebuild` with `"$@"`. Changing the wrapper alone doesn't invalidate existing cached binaries.

### Destination selection {#destination-selection}

Use `--destination simulator` or `--destination device` to cache, generate, and test for one destination:

```bash
tuist cache --destination simulator
tuist generate --destination simulator
tuist test --destination simulator

tuist cache --destination device
tuist generate --destination device
tuist test --destination device -- -destination 'platform=iOS,id=DEVICE_IDENTIFIER'
```

The default is `all`, which preserves every destination supported by your targets, including Mac Catalyst. A later `tuist cache` reuses cached slices and builds only the missing SDKs. Normal generation keeps a module's sources if any required slices are missing.

Restricted generation limits source targets to the selected destination and preserves native macOS targets, including macros. Neither restricted mode includes Mac Catalyst. Regenerate with `--destination all` to restore all destinations.

`tuist test --destination` uses and downloads only the selected destination's slices, so a simulator test run can use binaries from a simulator-only or a full warm. It fails when the destination passed to `xcodebuild` after `--` doesn't match, and `--destination device` requires a device `-destination`. Selective-testing hashes don't depend on the destination, so runs with different `--destination` values share test results.

Slice-by-slice caching supports iOS and macOS. A slice that builds fewer architectures than the SDK's standard set, such as an arm64-only simulator slice from `EXCLUDED_ARCHS[sdk=iphonesimulator*] = x86_64`, is cached under its architectures and only used by builds whose settings exclude the same architectures. Tuist reads those settings from the project's and targets' build settings and xcconfig files and from `XCODE_XCCONFIG_FILE`. Architecture settings it can't evaluate, such as values that reference other build settings, keep full-artifact caching, and so do other platforms and unsupported products. Legacy module caching always downloads full artifacts and requires `--destination all` when warming.

### Remote upload admission {#remote-upload-admission}

Modern module caching uses REAPI. When a busy cache temporarily rejects an upload with `RESOURCE_EXHAUSTED`, Tuist backs off with jitter, respects standard `google.rpc.RetryInfo` minimum delays, and retries within a bounded wait budget. Upload admission allows at most six retries per call. Each blob-upload operation shares one 60-second cumulative backoff budget across its presence checks, batch uploads, and streaming writes; concurrent waits each consume the budget, so repeated refusals do not grant every queued blob another minute of retries. Successful transfers do not consume this budget and are not cancelled when it runs out. Action-result publication has its own bounded budget. The exponential delay starts at one second and grows toward 30 seconds before proportional jitter. If a server's required delay exceeds the remaining budget, Tuist fails rather than retrying earlier than instructed. Cancellation interrupts backoff, and cache reads retain short retries so overload does not stall generation.

These defaults also help older Kura versions without retry hints. Longer retries absorb temporary contention, not sustained overload: reduce the [cache concurrency limit](#cache-concurrency-limit) on warm jobs or increase server capacity if rejections persist. See [Kura upload sizing](https://github.com/tuist/tuist/blob/main/kura/README.md#upload-admission-and-sizing) for pod-memory estimates and admission metrics.

### Configuration selection {#configuration-selection}

When warming the cache without passing `--configuration`, Tuist selects the build configuration to use in the following order:

1. The [`defaultConfiguration`](https://projectdescription.tuist.dev/documentation/projectdescription/tuist/generationoptions/defaultconfiguration) set in your manifest's `Project.Options.generationOptions`, if any.
2. Otherwise, the first build configuration of variant `debug`, sorted alphabetically by name.

To warm the cache for a specific configuration, pass it explicitly:

```bash
tuist cache --configuration Release
```

## Usage {#usage}

By default, when Tuist commands necessitate project generation, they automatically substitute dependencies with their binary equivalents from the cache, if available. Additionally, if you specify a list of targets to focus on, Tuist will also replace any dependent targets with their cached binaries, provided they are available. For those who prefer a different approach, there is an option to opt out of this behavior entirely by using a specific flag:

::: code-group
```bash [Project generation]
tuist generate # Only dependencies
tuist generate Search # Dependencies + Search dependencies
tuist generate Search Settings # Dependencies, and Search and Settings dependencies
tuist generate --cache-profile none # No cache at all
```

```bash [Testing]
tuist test
```
<!-- -->
:::

> [!WARNING]
> Binary caching is a feature designed for development workflows such as running the app on a simulator or device, or running tests. It is not intended for release builds. When archiving the app, generate a project with the sources by using `--cache-profile none`.

## Cache profiles {#cache-profiles}

Tuist supports cache profiles to control how aggressively targets are replaced with cached binaries when generating projects.

- Built-ins:
  - `only-external`: replace external dependencies only (system default)
  - `all-possible`: replace as many targets as possible (including internal targets)
  - `none`: never replace with cached binaries

Select a profile with `--cache-profile` on `tuist generate`:

```bash
# Built-in profiles
tuist generate --cache-profile all-possible

# Custom profiles (defined in Tuist Config)
tuist generate --cache-profile development

# Use config default (no flag)
tuist generate

# Focus on specific targets (implies all-possible)
tuist generate MyModule AnotherTarget

# Disable binary replacement entirely
tuist generate --cache-profile none
```

> [!NOTE]
> **Deprecated flag**
>
> The `--no-binary-cache` flag is deprecated. Use `--cache-profile none` instead. The deprecated flag still works for backwards compatibility.

Precedence when resolving the effective behavior (highest to lowest):

1. `--cache-profile none`
2. Target focus (passing targets to `generate`) → profile `all-possible`
3. `--cache-profile <value>`
4. Config default (if set)
5. System default (`only-external`)

## Supported products {#supported-products}

Only the following target products are cacheable by Tuist:

- Frameworks (static and dynamic), including test-support frameworks that depend on [XCTest](https://developer.apple.com/documentation/xctest) or Swift Testing
- Libraries (static and dynamic), including test-support libraries that depend on XCTest or Swift Testing
- Bundles
- Swift Macros

Test bundles remain excluded from the module cache. This means `unitTests` and `uiTests` targets are not cached as binaries, but regular framework and library targets that tests depend on can be cached even when they link XCTest or Swift Testing.

Cached library `.xcframework`s preserve the metadata needed by generated projects to import them, including Swift modules and public C/Objective-C headers when the source target declares public headers.

> [!NOTE]
> **Upstream dependencies**
>
> When a target is non-cacheable it makes the upstream targets non-cacheable too. For example, if you have the dependency graph `A > B`, where A depends on B, if B is non-cacheable, A will also be non-cacheable.

## Analytics {#analytics}

Open **Module Cache → Modules** in your project's dashboard to find modules with frequent misses. Select the environment you want to improve, such as **CI**, and a date range. The overview shows cache hits, misses, and modules with misses; opening a module shows its history and the reason assigned to each observation.

The **Misses** dropdown selects a count and explanation for one reason. The chart shows the distribution of all four reasons. On a module's page, use the history's **Reason** filter to inspect individual occurrences. Hover over a reason badge, or focus it with the keyboard, for its definition.

### Miss reasons {#miss-reasons}

| Reason | What it means |
| --- | --- |
| **Changed** | The module's own compared inputs changed. These include file hashes, build settings, the resolved configuration, and the compiler identifier. A source edit is only one possible cause. |
| **Upstream** | The module's own compared inputs stayed the same, but its dependency or external-package hash changed. The module's source files can be untouched. |
| **Cold** | There is no earlier module observation to compare with, or the reported inputs do not explain the miss and there is no qualifying evidence of earlier remote availability. Cold does not prove that the module was never cached. |
| **Evicted** | The exact cache key previously had a remote hit in the same project at the same recorded cache endpoint, but now misses. |

For misses labeled **Evicted**, the artifact was previously downloaded from the remote cache but could not be reused this time. Eviction is the likely cause, though access or download failures can also explain the miss. Tuist only assigns this label when it finds an earlier remote hit; previous misses and local hits are not enough.

For example:

| Scenario | Classification |
| --- | --- |
| A module misses with no earlier observation or qualifying remote hit | Cold |
| A changes; B depends on A, and C depends on B; all three keys change | A is Changed; B and C are Upstream |
| The compiler version changes after warming, with sources and settings unchanged | Affected misses are Changed when both observations report the compiler inputs |
| An exact key was downloaded remotely, then misses after its artifact is evicted | Evicted, when the earlier hit qualifies as evidence |
| A key repeatedly misses and was never successfully warmed | It can remain Cold |

Reasons describe observations; they are not permanent labels attached to a key. For example, the first miss after a compiler upgrade can be Changed, while a later miss for that new key can be Cold if it was never observed as available remotely.

### Improving the cache hit rate {#improving-cache-hit-rate}

1. **Choose a consistent baseline.** Start with CI and a representative date range. Sort modules by misses, then consider their hit rates, dependents, and build cost. Fixing a frequently missed, expensive dependency can save more time than improving the hit rate of a tiny module. Compare the same environment and similar workloads after making a change.
2. **Investigate Changed misses.** Open the relevant runs and compare their full keys and reported inputs. Align warming and consuming jobs on the intended Xcode/compiler version, configuration, and target destinations. Warm again after intentional changes. If volatile generated files or environment-dependent settings invalidate otherwise stable modules, investigate those inputs. Keep inputs that affect binary compatibility in the hash.
3. **Follow Upstream misses to the changed dependency.** Inspect its history to find the direct change. Warming the resulting keys can restore reuse. If a frequently changing implementation invalidates many expensive dependents, consider smaller modules or stable interfaces as described under [Efficiency](#efficiency).
4. **Check warming coverage for Cold misses.** Verify that warming selects the required modules, uses the consuming job's configuration and environment, and successfully uploads the artifacts. Check the full keys used by the actual CI jobs. If warming and consumption request different keys, inspect the hashing inputs before assuming the cache was evicted. Repeated misses with no earlier successful upload are possible even when the module's sources have not changed.
5. **Use the evidence for Evicted misses.** Confirm the consuming run's key and endpoint, then inspect the consuming run's cache warnings and the warming job's upload outcome. Check retention or eviction when applicable. Rewarm the required artifacts and verify a subsequent hit. If they still miss, share the relevant run links and logs with support.

For a hash comparison, run this in each relevant environment, using the configuration you intend to warm and consume:

```bash
tuist hash cache --configuration Debug --verbose
```

Compare the module's full hash and component block. Repeating the command on the same unchanged machine should normally produce the same result; compare the actual warming and consuming environments to investigate a mismatch. Neither command needs to hit the cache. See <.localized_link href="/guides/features/projects/hashing#debugging">hashing diagnostics</.localized_link> for further checks.

## Efficiency {#efficiency}

The level of efficiency that can be achieved with binary caching depends strongly on the graph structure. To achieve the best results, we recommend the following:

1. Avoid very nested dependency graphs. The shallower the graph, the better.
2. Define dependencies with protocol/interface targets instead of implementation ones, and dependency-inject implementations from the top-most targets.
3. Split frequently-modified targets into smaller ones whose likelihood of change is lower.

The above suggestions are part of the <.localized_link href="/guides/features/projects/tma-architecture">The Modular Architecture</.localized_link>, which we propose as a way to structure your projects to maximize the benefits not only of binary caching but also of Xcode's capabilities.

## Recommended setup {#recommended-setup}

We recommend having a CI job that **runs in every commit in the main branch** to warm the cache. This will ensure the cache always contains binaries for the changes in `main` so local and CI branch build incrementally upon them.

> [!TIP]
> **Keep cache warming isolated**
>
> Run `tuist cache` in a dedicated CI step without subsequent steps that depend on the generated workspace. Since `tuist cache` modifies the workspace for cache building purposes, any CI steps that need the workspace should run `tuist generate` first to get a fresh, usable workspace.

> [!TIP]
> **Cache warming uses binaries**
>
> The `tuist cache` command also makes use of the binary cache to speed up the warming.

The following are some examples of common workflows:

### A developer starts to work on a new feature {#a-developer-starts-to-work-on-a-new-feature}

1. They create a new branch from `main`.
2. They run `tuist generate`.
3. Tuist pulls the most recent binaries from `main` and generates the project with them.

### A developer pushes changes upstream {#a-developer-pushes-changes-upstream}

1. The CI pipeline will run `xcodebuild build` or `tuist test` to build or test the project.
2. The workflow will pull the most recent binaries from `main` and generate the project with them.
3. It will then build or test the project incrementally.

## Configuration {#configuration}

### Cache concurrency limit {#cache-concurrency-limit}

Set `TUIST_CACHE_CONCURRENCY_LIMIT` to a positive integer to limit both downloads and uploads. For example, reduce the load on a small self-hosted cache in warm jobs:

```bash
TUIST_CACHE_CONCURRENCY_LIMIT=2 tuist cache
```

When unset, REAPI uploads use eight transfer tasks. Downloads use eight when any blob requires ByteStream and 32 for batch-only plans. The legacy HTTP cache path defaults to 100; that default does not apply to REAPI. Invalid values, including the previously documented `none`, retain the defaults rather than removing limits. Use `unset TUIST_CACHE_CONCURRENCY_LIMIT` to restore the defaults.

Limits apply per transfer operation, not globally across operations or CI jobs. Three simultaneous warms with a limit of two can have six uploads active against the same cache. Consumer jobs can leave the variable unset to retain default download parallelism.

### Cache warm scratch directory {#cache-warm-scratch-directory}

By default, `tuist cache` creates a temporary scratch directory for build intermediates and assembled cache artifacts, then removes it when cache warming finishes. To keep those files under a directory you manage, set `TUIST_CACHE_WARM_SCRATCH_DIRECTORY`.

The path can be absolute or relative to the current working directory. Tuist creates the directory when it does not exist. If it already exists, it must be an empty directory.

When this environment variable is set, Tuist leaves the directory and its contents in place after the command finishes. The caller is responsible for cleaning it before the next cache warm. When the variable is unset, Tuist continues to use and remove a temporary directory.

Tuist rejects a caller-owned scratch directory when a foreign build target needs to be warmed. Foreign build scripts control their own output locations, so Tuist cannot guarantee that those outputs stay inside the scratch directory.

### Code coverage {#code-coverage}

A target from the module cache is a prebuilt binary, and a test run measures its code only when that binary was built with coverage counters. This section describes how the cache handles coverage; to set up coverage end to end, see <.localized_link href="/guides/features/test-code-coverage/generated-xcode-project">Code Coverage</.localized_link>. Turn coverage on for your project in `Tuist.swift`:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            coverage: .coverage(enabled: true)
        )
    )
)
```

With `enabled`, every command and every environment reads one instrumented variant of the cache for your project's own targets, so a single warm on CI serves CI and local machines:

| Command | Your project's targets | External packages |
| --- | --- | --- |
| `tuist cache` (Debug configuration) | Warms instrumented binaries | Warms plain binaries |
| `tuist cache` (Release configuration) | Warms plain binaries | Warms plain binaries |
| `tuist hash cache` | Prints the instrumented keys | Prints the plain keys |
| `tuist generate` | Reads instrumented binaries | Reads plain binaries |
| `tuist test` | Reads instrumented binaries | Reads plain binaries |

The option applies to every configuration Xcode treats as Debug. Release builds are never instrumented. Tuist also links the profile runtime in those configurations (`CLANG_COVERAGE_MAPPING_LINKER_ARGS`), so builds that don't collect coverage still link the instrumented binaries, and turns on coverage in the test action of the schemes it generates automatically and of the schemes you define that leave `coverage` unset.

A scheme you define follows the option unless it sets coverage itself: `.options(coverage: false)` keeps it off and `.options(coverage: true)` keeps it on whatever the option says. Test plans decide coverage themselves, and `-enableCodeCoverage` still overrides a run, as in Xcode. A run that reads instrumented binaries without collecting coverage builds and tests normally. When a run collects coverage but your project's targets came from the cache as plain binaries, Tuist warns that their coverage isn't measured.

The `TUIST_COVERAGE_ENABLED` environment variable (`1` or `0`) takes precedence over `coverage: .coverage(enabled:)`. Set it for a whole environment, such as a CI workflow, rather than for a single command, so that the commands that warm the cache and the ones that read it agree.

`prefixMapping` (see the <.localized_link href="/guides/features/cache/xcode-cache#coverage-with-prefix-mapping">Xcode cache</.localized_link>) has its own override: the `TUIST_COVERAGE_PREFIX_MAPPING` environment variable (`1` or `0`) takes precedence over `coverage: .coverage(prefixMapping:)`.

Overriding to off reads the plain variant, which a cache warmed with coverage on doesn't fill, so those targets build from source. A Release warm always warms plain binaries.

> [!IMPORTANT] KEEP THE VALUES THE SAME EVERYWHERE
> `enabled` and `prefixMapping` change the build settings and cache keys of your project's targets, and the selective-testing hashes of its test targets. Set them to the same value on every machine that shares the cache, and don't derive them from the environment (for example from `Environment.isCI`): a value that differs between CI and local machines gives them different keys. The same goes for the environment variables: a run with `TUIST_COVERAGE_ENABLED=0` doesn't reuse the binaries or the selective-testing results of runs with coverage on.

Keep in mind:

- Instrumented binaries are larger: about 20–30% for static archives and dynamic libraries. Debug builds run at the same speed.
- Xcode's coverage report never shows code that came from the cache, with or without this option. Tuist's coverage upload measures it. To see a target's coverage in Xcode, focus it with `tuist generate <target>` so it builds from source.

## Troubleshooting {#troubleshooting}

### It doesn't use binaries for my targets {#it-doesnt-use-binaries-for-my-targets}

Ensure that the <.localized_link href="/guides/features/projects/hashing#debugging">hashes are deterministic</.localized_link> across environments and runs. This might happen if the project has references to the environment, for example through absolute paths. You can use the `diff` command to compare the projects generated by two consecutive invocations of `tuist generate` or across environments or runs.

Also make sure that the target doesn't depend either directly or indirectly on a <.localized_link href="/guides/features/cache/module-cache#supported-products">non-cacheable target</.localized_link>.

### Missing symbols {#missing-symbols}

When using sources, Xcode's build system, through Derived Data, can resolve dependencies that are not declared explicitly. However, when you rely on the binary cache, dependencies must be declared explicitly; otherwise you'll likely see compilation errors when symbols can't be found. To debug this, we recommend using the <.localized_link href="/guides/features/projects/inspect/implicit-dependencies">`tuist inspect dependencies --only implicit`</.localized_link> command and setting it up in CI to prevent regressions in implicit linking.
