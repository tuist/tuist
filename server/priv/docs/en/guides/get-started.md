---
{
  "title": "Get started",
  "titleTemplate": ":title · Guides · Tuist",
  "description": "Pick the Tuist path that matches how your app is built today: Xcode, generated Xcode projects, Gradle, Elixir, Rust, Bazel, or Struo."
}
---
# Get started {#get-started}

Pick the path that matches how your app is built today. Each one walks through what to install, how to enable caching, insights, and testing features, and how to verify the setup end-to-end. You can adopt them independently, or combine them if you ship on more than one platform.

Most paths use the <.localized_link href="/guides/install-tuist">Tuist command-line interface</.localized_link>. Elixir uses the Hex package, and Struo connects through its native Tuist provider; neither requires the Tuist CLI for its integration.

## Create the account and project with MCP {#account-and-project}

Agents can provision Tuist through the <.localized_link href="/guides/features/agentic-coding/mcp#configuration">MCP endpoint</.localized_link> at `https://tuist.dev/mcp`, without installing the Tuist CLI or navigating the dashboard:

1. Authenticate the MCP connection as the user. A connected workspace's read-only identity, an anonymous registration, or a build/CI token cannot create accounts or projects. The MCP authentication guide covers browser authorization and supported headless `auth.md` claims; user consent and organizational SSO still apply.
2. Call `list_accounts` and choose the intended personal or organization account with `can_create_projects: true`. When a new team account is needed, `create_organization` with the agreed `handle` creates it for the signed-in user; it is not a replacement for user registration. Reuse an existing account rather than creating a duplicate.
3. Call `list_projects` to check for the intended project. If absent, call `create_project` with `account_handle`, `project_handle`, and an explicit `build_system`, then read it with `get_project`. Values are `xcode`, `gradle`, `bazel`, `mix`, `cargo`, and `once` (Struo). Choosing the build system explicitly avoids creating an Xcode project by default.
4. Configure the matching native integration below by editing the repository and running its build tools. MCP manages the hosted resources; it does not edit a checkout or run a local build. Gradle and Bazel also expose `get_gradle_integration_guide` and `get_bazel_integration_guide` through MCP.
5. Supply separate <.localized_link href="/guides/server/authentication#continuous-integration">build authentication</.localized_link> and confirm the actual build/test reports through MCP. An MCP credential does not sign in local build tools. A supported workload identity or scoped `TUIST_TOKEN` avoids browser login; the native integration determines whether a CLI is needed.

An account administrator can use `connect_amp_workspace` to authorize an Amp workspace, optionally limited to one Amp project, for build authentication. This grants CI access, including cache uploads, to **all current and future Tuist projects in the account**, so the administrator must approve that trust connection. It does not grant the orb account/project administration. See <.localized_link href="/guides/server/authentication#oidc-tokens">OpenID Connect authentication</.localized_link> for supported environments and renewal.

## Xcode project {#existing-xcode-project}

Keep your existing Xcode project or workspace and add Tuist capabilities one at a time. No project generation required.

<.localized_link href="/guides/get-started/existing-xcode-project">Start with an Xcode project →</.localized_link>

## Generated Xcode project {#generated-xcode-project}

Let Tuist define and generate your Xcode project from Swift manifests. Generated projects compress the complexity of modular Xcode projects into a concise, declarative description of the graph, and are a strict requirement for the <.localized_link href="/guides/features/cache/module-cache">module cache</.localized_link> and <.localized_link href="/guides/features/selective-testing/generated-xcode-project">selective testing</.localized_link>.

<.localized_link href="/guides/get-started/generated-xcode-project">Start with a generated project →</.localized_link>

## Gradle project {#gradle-project}

Connect a Gradle project to Tuist's remote cache, build insights, and test insights through the `dev.tuist` Gradle plugin.

<.localized_link href="/guides/get-started/gradle-project">Start with a Gradle project →</.localized_link>

## Elixir project {#elixir-project}

Connect an Elixir project to Tuist's build insights, test insights, flaky test detection, and test sharding through the `tuist_ex` Hex package.

<.localized_link href="/guides/get-started/elixir-project">Start with an Elixir project →</.localized_link>

## Rust project {#rust-project}

Run Cargo through the Tuist CLI to report builds and individual test results, including doctests, and investigate flaky tests.

<.localized_link href="/guides/get-started/rust-project">Start with a Rust project →</.localized_link>

## Bazel project {#bazel-project}

Point a Bazel workspace at Tuist's Remote Execution API cache and Build Event Service to share cache hits and insights across your team and CI.

<.localized_link href="/guides/get-started/bazel-project">Start with a Bazel project →</.localized_link>

## Struo project {#struo-project}

<a id="once-project"></a>

Connect Struo's cacheable scripts and build graphs to Tuist for shared caching, live build and test insights, hosted test sharding, and application previews.

<.localized_link href="/guides/get-started/struo-project">Start with a Struo project →</.localized_link>
