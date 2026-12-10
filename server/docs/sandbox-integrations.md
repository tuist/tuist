# Sandbox SDK integrations

Tuist Sandboxes plug into third-party sandbox SDKs through adapters that call
the public Sandboxes API (`/api/accounts/:account_handle/sandboxes`). Each
adapter maps that API onto the SDK's common interface and declares only the
capabilities Tuist really supports. macOS (`platform: "darwin"`) is first class
in every adapter: no other provider in these SDKs offers it.

Each released adapter gets a public guide under Guides → Sandboxes, written
for users: install, authenticate, examples, and no gaps or internals. Today
that is `server/priv/docs/en/guides/features/sandboxes/ai-sdk.md` and
`mastra.md` next to it. Add a guide
when an adapter is released, not before.

When the Sandboxes API gains or changes a capability, update this page, the
public guide and every adapter it affects in the same change: flip the capability, remove the
workaround, and rerun that adapter's live check. An adapter that keeps
reporting a capability as unsupported after Tuist ships it costs us users of
that SDK.

## Integrations

| SDK | Adapter | Upstream | Live check | Status |
| --- | --- | --- | --- | --- |
| [Sandbox SDK](https://sandbox-sdk.app/) (opencoredev/sandbox-sdk) | `@opencoredev/sandbox-sdk/tuist`, in-tree provider under `packages/sdk/src/providers/tuist/` | PR to opencoredev/sandbox-sdk | `tests/tuist.live.test.ts`, their `runConformance` suite | Built, conformance passes on Linux and macOS; not yet upstreamed |
| [Sandbox SDK](https://sandbox-sdk.sh/) (dancer/sandbox) | `@sandbox-sdk/tuist`, package `packages/tuist` | PR to dancer/sandbox (unreleased project) | `bun run verify:tuist`, plus recorded replay fixtures | Built, verified on Linux and macOS; not yet upstreamed |
| [Sandbank](https://sandbank.dev/) (chekusu/sandbank) | `@sandbank.dev/tuist`, package `packages/tuist` | PR to chekusu/sandbank | Their integration and cross-provider conformance suites | Built, verified on Linux and macOS; not yet upstreamed |
| [Mastra](https://mastra.ai/docs/workspace/sandbox) (mastra-ai/mastra) | `TuistSandbox`, a `WorkspaceSandbox` shaped like `@mastra/e2b`, with a native `sandbox.filesystem`; package `mastra-sandbox/` (`@tuist/mastra-sandbox`) | PR adding `workspaces/tuist` to mastra-ai/mastra, which imports the `@internal/workspace` files the package vendors | Mastra's shared sandbox and filesystem conformance suites (`aube run test:conformance`), `aube run test:live`, and a real agent run (`examples/agent.ts`) | Released as `@tuist/mastra-sandbox` on npm; public guide at Guides → Sandboxes → Mastra. Sandbox conformance passes on macOS, and sandbox plus filesystem conformance on Linux (run with 5 GB workspaces, since staging's Linux node holds only one 10 GB sandbox); live tests and a real agent run pass on both. Not yet upstreamed |
| [OpenAI Agents SDK](https://developers.openai.com/api/docs/guides/agents/sandboxes) (openai/openai-agents-js) | `TuistSandboxClient` in `@openai/agents-extensions/sandbox/tuist`, under `packages/agents-extensions/src/sandbox/tuist/` | openai/openai-agents-js, like the E2B and Modal clients, proposed through an issue since upstream takes pull requests only from collaborators; branch `tuist-sandbox-client` on tuist/openai-agents-js. The Python `openai-agents` client is not built | Their unit tests (`test/sandbox/tuist.test.ts`), plus a staging harness over the whole session surface and real `SandboxAgent` runs | Built, verified on Linux and macOS; not yet upstreamed |
| [Vercel AI SDK 7](https://ai-sdk.dev/docs/reference/ai-sdk-core/sandbox) | `Experimental_SandboxSession` and `HarnessV1NetworkSandboxSession`, published by Tuist | Not upstream: Vercel only hosts its own sandboxes | Live contract tests and agent runs (`createBashTool`, `HarnessAgent`) | Released as `@tuist/ai-sdk-sandbox` on npm; public guide at Guides → Sandboxes → Vercel AI SDK |
| [Claude Agent SDK](https://code.claude.com/docs/en/agent-sdk/overview) (TypeScript) | `@tuist/claude-agent-sdk-sandbox` in `claude-agent-sdk-sandbox/`: an in-process MCP server with Claude Code-shaped `Bash`, `Read`, `Write` and `Edit` tools over `@tuist/ai-sdk-sandbox`, plus `toolAliases` and the system prompt | Not upstream: the SDK has no sandbox slot, so tools are the integration | `aube run test:live` (tools through an MCP client), `examples/swift-agent.ts` (a real `query()` run) | Built; live tests pass on Linux and macOS, a real `query()` run with Claude Sonnet 5.5 built and tested a Swift package on macOS, and `query()` runs from the packed tarball (through an Anthropic-compatible proxy) ran `xcodebuild test` on an iOS Simulator and prepared a `repository` Mac of tuist/tuist; `repository` needs a token with the `ci` scope too, or the prebuild runs without the cache; not yet on npm |
| [Harbor](https://harborframework.com/) (harbor-framework/harbor), the framework behind Terminal-Bench | `TuistEnvironment` in `src/harbor/environments/tuist.py` (`--env tuist`, `--ek platform=macos`), a Python client of the REST API over `httpx`, with no install extra | [harbor-framework/harbor#4733](https://github.com/harbor-framework/harbor/pull/4733), from tuist/harbor | Their unit tests (`tests/unit/environments/test_tuist.py`), plus `harbor trial start` and `harbor run` against staging | PR open. On Linux, example tasks with Docker Compose sidecars pass, and Terminal-Bench 2.0 `fix-git` with Claude Code scores 1.0; on macOS, a Swift task (`examples/tasks/hello-xcode`) passes with the oracle and with Claude Code. Linux runs every task under `docker compose` in the sandbox; macOS runs the task on the Mac without containers, so Compose tasks need Linux |

The Python `claude-agent-sdk` has no Tuist adapter yet: Python has no
Sandboxes API client to build its tools on, and file endpoints (gap 1) would
make one small.

Credentials: every adapter takes an account token with
`account:sandboxes:write` and the account handle (`TUIST_TOKEN`,
`TUIST_ACCOUNT`, optional `TUIST_URL`).

Other multi-provider SDKs that accept outside adapters and have no Tuist
adapter yet: [ComputeSDK](https://github.com/computesdk/computesdk),
[sandboxRouter](https://github.com/gigialc/sandboxrouter),
[Beachside](https://github.com/beachside-compute/beachside),
[Sandbox Kit](https://github.com/sandbox-kit/kit), and the Python libraries
[cased/sandboxes](https://github.com/cased/sandboxes) and
[bespokelabs sandbox-router](https://github.com/bespokelabsai/sandbox-router).

## How the adapters work around the API

- Files go through `exec` as base64 in chunks (64 KiB writes, 512 KiB reads),
  and larger writes go through `POST .../uploads` presigned URLs. Mastra reads
  and writes through `GET`/`PUT .../files` and runs only stat, list, mkdir,
  move and delete through `exec`.
- Streaming processes are detached `POST .../commands` with ND-JSON logs,
  stdin and cancel. Starts send a client `id` and stdin an `offset`, so
  retries are safe.
- Long commands (a timeout above about 90 s) run as detached commands too,
  since gateways cut requests at about 100 s and a node reconnect cancels a
  synchronous `exec` with `node_disconnected`.
- Environment variables are added to each command, since create takes none.
- Mastra wraps each stdin command so it marks its own stdin closed on exit
  (gap 13), and cancels a command at its timeout itself (gap 14).
- Harbor installs Docker in each Linux sandbox and runs the task's image
  under `docker compose` (gap 15). On macOS it maps Harbor's root paths
  (`/logs`, `/tests`, ...) into the runner's home with synthetic firmlinks,
  since the system volume is read-only.
- Snapshots, Linux ports, PTYs and network policy are declared unsupported.

## Gaps in the Sandboxes API

Ordered by how many adapters each one limits. Each entry names what it
unblocks.

1. **File metadata endpoints** (all seven). `GET`/`PUT .../:sandbox_id/files?path=`
   stream raw bytes, and Mastra and the OpenAI Agents client use them; the
   other adapters still move files through `exec`, so a Claude `Edit` moves
   the whole file twice. Stat, list, mkdir, move and delete still need a
   script through `exec`, which limits a command to about 128 KiB (one bash
   argument) and caps output at 1 MiB per stream, so a large listing spills
   to a temporary file.
2. **Programmatic port access, and ports on Linux** (all six). Exposed macOS
   URLs need a signed-in member's browser, so no SDK can call them: a
   per-exposure bearer header or signed URL would make previews work, and an
   opt-in public visibility would allow share links. Linux answers
   `ports_unsupported`, which also blocks bridge-backed AI SDK harnesses
   (Claude Code, Codex) on Linux.
3. **Snapshots of any sandbox** (six). Create, restore and delete with an
   expiry, and create from a snapshot. Only repository prebuilds exist today.
   Unblocks snapshot capabilities, `from`/template options, AI SDK harness
   templates, Mastra checkpoints, and Harbor task images built once instead
   of per trial.
4. **`env` on create, and `env`, `cwd` and `args` on `exec`** (four;
   detached commands already take them). Removes the shell prelude adapters
   add to every command.
5. **Client-chosen `id` on create** (three). Commands already take one; a
   create whose answer is lost cannot be retried safely. When Harbor's start
   timeout cancels a create in flight, the adapter waits a minute for its
   answer; past that, the sandbox it made is never deleted.
6. **`name` and `labels` on create** (OpenCore). Returned by show and list,
   filterable, names unique per account. Today keyed lookups run a command in
   every running sandbox and cannot find a paused one.
7. **An `exec` that takes the script in the body or on stdin, and reports
   truncation** (two). Output past 1 MiB is dropped silently.
8. **Egress policy and outbound header injection** (AI SDK, OpenCore, Claude
   Agent SDK, Harbor). For `setNetworkPolicy`, Harbor's `no-network` and
   `allowlist` task policies, and credential brokering instead of
   forwarding real credentials into the guest, such as the `env` the Claude
   tools add to every command.
9. **Idle behavior** (OpenCore, Claude Agent SDK). `idle_timeout_seconds` on
   create, and no pause of a Linux sandbox while a process a command started
   is still alive (today it pauses 20 s after the last command ends, which
   stops a server an agent starts with `&`).
10. **A PTY or persistent shell endpoint** (OpenCore, OpenAI Agents, Claude
    Agent SDK). For terminal capabilities, and a Claude `Bash` tool that keeps
    `cd` and exported variables between calls the way Claude Code's does.
    The OpenAI Agents client wraps `tty` commands in `script(1)` with stdin,
    which gives a real terminal on both platforms (resize and job control
    excepted), and restores SIGINT, which commands inherit ignored.
11. **Command logs** (OpenCore, Claude Agent SDK). Keep stdout/stderr order
    across streams, which the Claude `Bash` tool returns one after the other,
    and send raw bytes, so a UTF-8 character split across reads survives. A `lost`
    command should carry a reason.
12. **Create waits and failed creates** (Sandbank, OpenCore, Claude Agent
    SDK). An optional wait
    for room instead of an immediate `fleet_busy`, and refused creates should
    not leave `error` rows in the account's sandbox list. On staging, Linux
    creates answered `fleet_busy` for more than five minutes at a time
    (2026-12). Later, creates were accepted and then failed with "no node has
    memory or disk left": the single Linux node's 60 GB disk budget fits one
    sandbox with a 10 GB workspace (34 GB reserved), and a sandbox paused for
    memory keeps its disk reservation, so a second create never fits.
13. **A stdin command that exits stays `running`** (Mastra, OpenAI Agents,
    AI SDK). With `stdin: true`, the guest's stdin feeder waits for
    `stdin_closed` before the exit code is written, so `head -1` or `read` exit but the command
    reports `running` until the client closes stdin or the deadline. The
    feeder should end when the process exits. The OpenAI Agents client prints
    an exit marker and closes stdin itself.
14. **Command timeouts are coarse** (Mastra). `CommandWatchWorker` kills a
    command at its `timeout_ms` on a 15-second check, and `deadline_at`
    rounds to whole seconds, so `timeout_ms: 100` lets `sleep 10` finish
    with exit 0. Enforcing the deadline in the guest would remove Mastra's
    client-side timer.
15. **Docker and OCI images on Linux** (Harbor). Linux templates ship
    without Docker, so Harbor installs it in every sandbox (about 15 s), and
    the guest kernel has neither nf_tables nor the iptables `raw` table, so
    `dockerd` starts only with legacy iptables and
    `DOCKER_INSECURE_NO_IPTABLES_RAW=1`. A template with Docker, those
    kernel modules, or a create that boots a task's OCI image directly would
    remove the setup. Docker keeps its images on the workspace disk, so
    container tasks also need large workspaces (gap 12).
