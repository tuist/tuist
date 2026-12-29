# Tuist

Monorepo for the Tuist CLI, services, companion apps, and infrastructure. Read the
nearest `AGENTS.md` before working in a subsystem. Paths below are repository-relative.

## Subsystems

| Directory | Scope |
| --- | --- |
| [.github/](.github/AGENTS.md) | Automation, actions, and community notifications |
| ci/ | Buildkite plugins and GitLab cache templates; read the component guide |
| [cli/](cli/AGENTS.md) | Swift CLI, project generation, caching, and server client |
| [server/](server/AGENTS.md) | Phoenix application, analytics, and native build/test processors |
| [codebase-search/](codebase-search/AGENTS.md) | Bounded hosted source-code search |
| [registry/](registry/AGENTS.md) | Stateless package registry read frontend |
| [rex/](rex/AGENTS.md) | Rex terminal plugin: Tuist sandboxes and a live simulator in a pane |
| [pulse/](pulse/AGENTS.md) | Pulse, Tuist's observability database |
| [kura/](kura/AGENTS.md) | Rust distributed cache mesh |
| [cas-plugin/](cas-plugin/AGENTS.md) | Xcode CAS plugin and per-machine proxy |
| [tuist_ex/](tuist_ex/AGENTS.md) | Elixir build and test instrumentation |
| [condukt/](condukt/AGENTS.md) | Elixir agent framework and native sandboxes |
| [ai-sdk-sandbox/](ai-sdk-sandbox/AGENTS.md) | Vercel AI SDK sandbox adapter for Tuist sandboxes |
| [opencode-sandbox/](opencode-sandbox/AGENTS.md) | OpenCode plugin that runs its tools in Tuist sandboxes |
| [smolagents-sandbox/](smolagents-sandbox/AGENTS.md) | smolagents code executor for Tuist sandboxes (Python) |
| [mastra-sandbox/](mastra-sandbox/AGENTS.md) | Mastra workspace sandbox provider for Tuist sandboxes |
| [openai-agents-sandbox/](openai-agents-sandbox/AGENTS.md) | OpenAI Agents SDK sandbox client for Tuist sandboxes |
| [claude-agent-sdk-sandbox/](claude-agent-sdk-sandbox/AGENTS.md) | Claude Agent SDK tools for Tuist sandboxes |
| [deepagents-sandbox/](deepagents-sandbox/AGENTS.md) | LangChain Deep Agents sandbox backends (Python and JS) for Tuist sandboxes |
| [tuist_common/](tuist_common/AGENTS.md) | Shared Elixir utilities |
| [mldsa/](mldsa/AGENTS.md) | ML-DSA-65 NIF for license signatures |
| [atlas/](atlas/AGENTS.md) | Internal operations app |
| [gradle/](gradle/AGENTS.md) | Gradle plugin |
| [app/](app/AGENTS.md), [android/](android/AGENTS.md) | Companion apps |
| [luft/](luft/AGENTS.md) | Luft, the Rust-core client built alongside the companion apps |
| [luft-server/](luft-server/AGENTS.md) | Luft's API at `luft.work/api`, an OpenID Connect relying party of Tuist |
| [noora/](noora/AGENTS.md) | Phoenix component library and Storybook, documented at `tuist.dev/noora` |
| [socials/](socials/AGENTS.md) | Noora-designed image cards for posts on X and LinkedIn |
| [slack/](slack/AGENTS.md) | Public Slack invitation app |
| [tuist-ops/](tuist-ops/AGENTS.md) | Internal operations and access approvals |
| [kube-impersonator/](kube-impersonator/AGENTS.md) | Kubernetes access policy sidecar |
| [infra/](infra/AGENTS.md) | Helm charts, controllers, clusters, and VM images |
| [search/](search/AGENTS.md) | Typesense and indexers |
| [status/](status/AGENTS.md) | Cloudflare status-page worker |
| [grafana-datasource/](grafana-datasource/AGENTS.md) | Go/React Grafana plugin |
| [handbook/](handbook/AGENTS.md) | Company handbook (VitePress) |
| [swifterpm/](swifterpm/AGENTS.md) | Swift package restoration and Bazel/Buck helpers |
| skills/ | Agent skills published to `tuist/agent-skills` |

## Guardrails

- When building a new Tuist product surface or materially changing its onboarding, define the first completed action that demonstrates use and include its account-level activation signal in the implementation, or record why the surface has no distinct signal. Test that successful completion counts and that setup, failures, and internal jobs do not. Keep customer content out of activation telemetry and document coverage and retention.
- Do not edit generated `CHANGELOG.md` files.
- Edit English source content only. Never edit translation `.po` files or the
  apps' non-English string catalogs; the l10n translation workflow owns them. Gettext
  `.pot` templates may be updated.
- Keep Swift project prefix mapping enabled. Resolve test fixtures and snapshots
  through `TuistTestSupport` and the runtime checkout (`TUIST_CONFIG_SRCROOT`), not
  compiler-remapped `#file` or `#filePath` paths.
- Persist Luft product data in Luft, including conversations, prompts, settings, integrations and execution state. Tuist's role for Luft is limited to identities, organizations and sandbox provisioning; do not add Luft product persistence to Tuist.
- When changing stored customer data (schemas, relationships, object-storage
  layouts, collection, or retention), update `server/data-export.md`. See
  `server/AGENTS.md` for the required export documentation details.
- Before operating on shared infrastructure, read `infra/AGENTS.md`, including
  its human-only elevation rules.
- Never commit `provenance = "github-attestations"` into the root `mise.lock`.
  A local `mise install` records it, but release and deploy workflows install
  with attestations off and then refuse the tool (`mise-lock.yml` checks this).

## Commits and pull requests

Use conventional commits with the affected subsystem as scope, for example
`fix(cli): resolve cache artifact upload issue`. Established scopes are `app`,
`android`, `server`, `atlas`, `codebase-search`, `registry`, `code`,
`slack`, `pulse`, `kura`, `luft-server`, `rex`, `cli`, `tuist-ex`, `noora`, `condukt`, `ai-sdk-sandbox`, `opencode-sandbox`, `mastra-sandbox`, `openai-agents-sandbox`, `smolagents-sandbox`, `claude-agent-sdk-sandbox`, `deepagents-sandbox`, `skills`, `search`, `status`,
`grafana-datasource`, `docs`, and `handbook`.

PR descriptions must explain what changed, why, the root cause for fixes, relevant
alternatives, user/developer impact, and validation actually run. Preserve the
reasoning, not just a file list.

For reviews, use the project-specific context in
[Tuist Elixir review](.blick/skills/tuist-elixir-review/SKILL.md) or
[Tuist Swift review](.blick/skills/tuist-swift-review/SKILL.md), as applicable.
Only report findings whose cited line appears in the diff.

## Maintaining guidance

Keep instructions at the narrowest scope that needs them; children inherit parent
rules. Add a nested `AGENTS.md` only for distinct commands, boundaries, or
non-obvious constraints. Do not repeat parent rules, inventory source files, or
record session history. Put architecture and operational procedures in existing
READMEs/runbooks and link to them. Update guidance when its instructions change,
not for every code edit. `CLAUDE.md` aliases should continue to point to `AGENTS.md`.
