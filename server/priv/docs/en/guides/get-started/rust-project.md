---
{
  "title": "Rust project",
  "titleTemplate": ":title · Get started · Guides · Tuist",
  "description": "Connect your Rust project to Tuist to track builds and tests, including doctests, and find flaky tests."
}
---
# Rust project {#rust-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/rust-project
```

:::

## Prerequisites

- A Rust project built with Cargo.
- The Tuist CLI and a Tuist account.

Tuist works with your existing Cargo project. You don't need to add a Rust dependency or change how your project builds.

## Connect the project

Install the <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link> and Rust. Create or reuse the project through <.localized_link href="/guides/get-started#account-and-project">MCP account and project setup</.localized_link> with `build_system: "cargo"`; the dashboard's **Cargo (Rust)** option is an alternative. Add the returned project handle to the workspace's root `Cargo.toml`:

```toml
[workspace.metadata.tuist]
project = "account/project"
# url = "https://your-tuist-server.example.com"
```

Cargo ignores `metadata` tables, so this doesn't change how your project builds. For a single crate without a `[workspace]` table, use `[package.metadata.tuist]` instead. The table accepts the same settings as a `tuist.toml` file, which you can use instead, for example when the repository has projects for other build systems too. When both exist, `tuist.toml` takes precedence.

Supply an authorized `TUIST_TOKEN` or supported workload identity to run without browser login. MCP authentication does not authenticate Cargo's Tuist wrapper. For interactive use without supplied credentials, `tuist auth login` is an alternative. Use scoped CI credentials rather than a personal login; see <.localized_link href="/guides/server/authentication#account-tokens">account tokens</.localized_link>. You can also set `TUIST_PROJECT` instead of adding a configuration file, and `TUIST_URL` if you use a self-hosted server.

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo test --workspace
```

Use the same arguments you normally pass to Cargo, including features, toolchains, and test filters. Cargo keeps its usual output and exit code, even if Tuist can't upload a report.

## Keep typing Cargo

With [mise's command wrappers](https://mise.jdx.dev/dev-tools/shims.html#command-wrappers) enabled, add this to `mise.toml`:

```toml
[wrappers.cargo]
command = "tuist"
args = ["cargo"]
```

Run `mise reshim` after adding the wrapper. You can then use `cargo build`, `cargo check`, and `cargo test` as usual. Mise runs them through Tuist for you.

> [!TIP] Coding agents
> This is useful when working with coding agents: they can keep running `cargo build` and `cargo test` without being reminded to add the `tuist` prefix.

## Compilation cache

`tuist cargo build` automatically caches eligible compilations, dependencies and build-script runs, locally and through Kura's remote cache. No additional tool or cache configuration is needed. The cache is experimental, is qualified on Apple silicon Macs, and doesn't yet cover every compilation. See <.localized_link href="/guides/features/cache/rust">Rust cache</.localized_link> for supported compilations, authentication, and how to verify reuse.

## Build insights

Open **Builds** in the dashboard to see how long your builds take and compare local builds with CI. Select a build to find the crates that took longest to compile and inspect its warnings and errors.

The compiler timings are for crates, not individual source files. See <.localized_link href="/guides/features/build-insights/rust">Rust Build Insights</.localized_link> for more on reading a build report.

## Test insights

Run your tests as usual:

```sh
tuist cargo test --workspace
```

Open **Tests** in the dashboard to see passed, failed, and ignored tests, including doctests. Cargo reports suite durations, but stable libtest does not expose per-test timings.

To run only doctests:

```sh
tuist cargo test --doc
```

Read more in <.localized_link href="/guides/features/test-insights/rust">Rust Test Insights</.localized_link> and <.localized_link href="/guides/features/test-insights/flaky-tests/rust">Rust Flaky Tests</.localized_link>.

## Trademarks {#trademarks}

Rust and Cargo are trademarks of the Rust Foundation. Tuist isn't affiliated with or endorsed by the Rust Project or the Rust Foundation. The Rust logo in these guides is © the Rust Foundation, used under [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) and shown in a single color that follows the page theme.
