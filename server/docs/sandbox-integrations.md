# Sandbox SDK integrations

Tuist Sandboxes plug into third-party sandbox SDKs through adapters that call
the public Sandboxes API (`/api/accounts/:account_handle/sandboxes`). Each
adapter maps that API onto the SDK's common interface and declares only the
capabilities Tuist really supports. macOS (`platform: "darwin"`) is first class
in every adapter: no other provider in these SDKs offers it.

Each released adapter gets a public guide under Guides → Sandboxes, written
for users: install, authenticate, examples, and no gaps or internals. Today
that is `server/priv/docs/en/guides/features/sandboxes/ai-sdk.md`,
`mastra.md`, `openai-agents.md`, `deepagents.md` and `smolagents.md` next to it. Add a guide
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
| [OpenAI Agents SDK](https://developers.openai.com/api/docs/guides/agents/sandboxes) (openai/openai-agents-js) | `TuistSandboxClient`, a `SandboxClient` like the SDK's E2B and Modal clients built only on the public `@openai/agents-core/sandbox` interfaces; package `openai-agents-sandbox/` (`@tuist/openai-agents-sandbox`) | None: OpenAI closed the proposal (openai/openai-agents-js#2909) and asked for a Tuist-maintained package. The earlier in-tree client stays on the `tuist-sandbox-client` branch of tuist/openai-agents-js. The Python `openai-agents` client is not built | `aube run test` (fake API), `aube run test:live` over every session method with an independent HTTP verifier, and real `SandboxAgent` runs | Released as `@tuist/openai-agents-sandbox` on npm by `openai-agents-sandbox-release.yml`; public guide at Guides → Sandboxes → OpenAI Agents SDK. Verified on Linux and macOS, including runner-managed and pause-and-resume agent runs |
| [LangChain Deep Agents](https://docs.langchain.com/oss/python/deepagents/sandboxes) (Python and JS), also as a LangGraph backend | `TuistSandbox` (`BaseSandbox` subclass) in `deepagents-sandbox/`: `langchain-tuist` on PyPI with a `dcode --sandbox tuist` provider, `@tuist/deepagents-sandbox` on npm | Published by Tuist, then listed in LangChain's sandbox integrations docs (like `langchain-e2b`) | `python/tests/test_live.py`, `js/test/live.test.ts`, and Deep Agent runs (`examples/`) | Verified on Linux and macOS on staging, including real Deep Agent and `dcode` runs; public guide at Guides → Sandboxes → LangChain Deep Agents. Released by `deepagents-sandbox-release.yml` as both packages at one version; first release pending |
| [smolagents](https://huggingface.co/docs/smolagents/tutorials/secure_code_execution) (huggingface/smolagents) | `TuistExecutor`, used as `CodeAgent(executor=...)`; package `smolagents-sandbox/` (`tuist-smolagents` on PyPI). It keeps a Python process in the sandbox that holds the agent's variables and serves each step over a Unix socket through a short command, so it needs no port and no stdin | Not upstream: smolagents takes new integrations only as separate packages, so an upstream `executor_type="tuist"` (huggingface/smolagents#3437) was closed | `uv run pytest` (unit, and the sandbox-side scripts run locally), `tests/test_live.py` against real sandboxes, and `examples/agent.py` (a real `CodeAgent`) | Built, verified on Linux and macOS; public guide at Guides → Sandboxes → smolagents; published to PyPI as `tuist-smolagents` 0.1.0 |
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
  and larger writes go through `POST .../uploads` presigned URLs. Mastra and the
  Deep Agents backends read and write through `GET`/`PUT .../files`; Mastra
  runs only stat, list, mkdir, move and delete through `exec`, and Deep Agents
  writes over the endpoint's 50 MiB limit through `uploads`.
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
  since the system volume is read-only. The Deep Agents backends map Deep
  Agents' artifact roots to `/tmp/deepagents` on macOS for the same reason.
- Linux ports, PTYs and network policy are declared unsupported, and so are
  snapshots until each adapter adopts the snapshot endpoints (gap 3;
  ComputeSDK's is on a branch). Linux ports and programmatic port URLs now
  exist (gap 2) but no adapter uses them yet.

## Gaps in the Sandboxes API

Ordered by how many adapters each one limits. Each entry names what it
unblocks.

1. **File metadata endpoints** (all eight). `GET`/`PUT .../:sandbox_id/files?path=`
   stream raw bytes, and Mastra, the OpenAI Agents client and Deep Agents use them; the
   other adapters still move files through `exec`, so a Claude `Edit` moves
   the whole file twice. Stat, list, mkdir, move and delete still need a
   script through `exec`, which limits a command to about 128 KiB (one bash
   argument) and caps output at 1 MiB per stream, so a large listing spills
   to a temporary file.
2. **Programmatic port access, and ports on Linux** (all six). Built:
   Linux sandboxes forward and expose ports through a port
   relay on their node (macOS-only: reverse forwards and resumable
   sessions), and each exposure returns `access_token` and `access_url`. A
   program sends the token as the `X-Tuist-Port-Token` header or opens
   `access_url` (the URL with `tuist_port_token`), so ComputeSDK's `getUrl`
   can return `access_url`. `PUT .../ports/:port?visibility=public` makes a
   share link anyone can open, and `rotate_token=true` revokes every token.
   Each token belongs to the caller that listed the ports and is admitted
   only while that caller keeps access to the sandbox.
   Adapters still declare these unsupported until they adopt them, and
   Linux nodes without the relay still answer `ports_unsupported`.
3. **Snapshots of any sandbox** (six). Shipped on the server, not yet in
   adapters: `POST .../:sandbox_id/snapshots` (`name`, `expires_in_seconds`:
   an hour to 30 days, a week by default) saves a plain sandbox's disks on
   Linux and macOS and answers once its host holds it, with status `saving`
   until its upload to storage completes and `ready` once any host can
   restore it (wait for `ready` before restoring several copies at once);
   `GET .../snapshots`,
   `GET` and `DELETE .../snapshots/:snapshot_id`; create takes `snapshot_id`
   and boots the snapshot's platform, image and workspace. A running Linux
   sandbox is paused for the save and resumed with its processes; a running
   Mac restarts. Snapshots hold disks, not memory, so a sandbox created from
   one starts its processes afresh, and there is no in-place restore of an
   existing sandbox: create a new one from the snapshot and delete the old.
   An account holds at most 20. The CLI (`tuist sandbox snapshots`, `create
   --snapshot`) and MCP (`*_sandbox_snapshot(s)`, `create_sandbox` with
   `snapshot_id`) cover the same calls. Unblocks snapshot
   capabilities, `from`/template options (ComputeSDK's `snapshotId`), AI SDK
   harness templates, Mastra checkpoints, and Harbor task images built once
   instead of per trial. The ComputeSDK adapter implements snapshot create,
   list, delete and `snapshotId` on tuist/computesdk `add-tuist-snapshots`,
   tested only against stubbed requests until a live canary run; the other
   adapters still declare snapshots unsupported until they are updated and
   their live checks rerun.
4. **`env` on create, and `env`, `cwd` and `args` on `exec`** (four;
   detached commands already take them). Removes the shell prelude adapters
   add to every command.
5. **Client-chosen `id` on create** (three). Commands already take one; a
   create whose answer is lost cannot be retried safely. When Harbor's start
   timeout cancels a create in flight, the adapter waits a minute for its
   answer; past that, the sandbox it made is never deleted.
6. **Shipped: `name` and `labels` on create** (ComputeSDK, OpenCore, Deep
   Agents). Create takes `name` (1–128 characters: letters, digits, `.`, `_`,
   `-`, starting with a letter or digit) and `labels` (up to 32 string keys of
   letters, digits, `.`, `_`, `/`, `-` to strings of up to 255 characters);
   show and list return both (`labels` is `{}` without any), and list filters
   by `name=` (exact) and `labels[key]=value` (every pair must match; an
   object in MCP). A name is unique among the account's sandboxes until that
   sandbox is deleted: a second create answers 409 `name_taken`, whose
   message names the holder's id. A create without `name` gets a generated
   one such as `brisk-otter`, so `name` is set on every new sandbox. Both are
   fixed for life. `ssh <org>+<name>@tuist.run`
   attaches to a named sandbox. Adapters still to switch: ComputeSDK passes
   `name` and `metadata`; OpenCore and the Deep Agents backends can drop
   their keyed lookups through `exec`, which could not find a paused sandbox.
7. **An `exec` that takes the script in the body or on stdin** (two). Output
   past 1 MiB is dropped, which `stdout_truncated` and `stderr_truncated` now
   report.
8. **Egress policy and outbound header injection** (AI SDK, OpenCore, Claude
   Agent SDK, Harbor). For `setNetworkPolicy`, Harbor's `no-network` and
   `allowlist` task policies, and credential brokering instead of
   forwarding real credentials into the guest, such as the `env` the Claude
   tools add to every command.
9. **Idle behavior** (OpenCore, Claude Agent SDK, Deep Agents). `idle_timeout_seconds` on
   create, and no pause of a Linux sandbox while a process a command started
   is still alive (today it pauses 20 s after the last command ends, which
   stops a server an agent starts with `&`).
10. **A PTY or persistent shell endpoint** (OpenCore, OpenAI Agents, Claude
    Agent SDK). For terminal capabilities, and a Claude `Bash` tool that keeps
    `cd` and exported variables between calls the way Claude Code's does.
    The OpenAI Agents client wraps `tty` commands in `script(1)` with stdin,
    which gives a real terminal on both platforms (resize and job control
    excepted), and restores SIGINT, which commands inherit ignored.
11. **Command logs** (OpenCore, Claude Agent SDK, Deep Agents). Send a
    heartbeat while a command is quiet: gateways cut a silent log stream after
    about two minutes (HTTP/2 `INTERNAL_ERROR`), so clients must reconnect. Keep stdout/stderr order
    across streams, which the Claude `Bash` tool returns one after the other,
    and send raw bytes, so a UTF-8 character split across reads survives. A `lost`
    command should carry a reason. A server rollout ends open streams with a
    `node_disconnected` error line while the command keeps running, so clients
    also reconnect on that; the stream could instead wait for the node.
12. **Create waits and failed creates** (Sandbank, OpenCore, Claude Agent
    SDK, Deep Agents). An optional wait
    for room instead of an immediate `fleet_busy` (now the default 25 s wait;
    `wait_for_capacity: false` on create and resume answers at once, for
    routers that fall back to another provider), and refused creates should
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
14. **Command timeouts without `timeout_ms` are coarse** (Mastra). A command
    started with `timeout_ms` is killed in the guest at its deadline. One
    without it follows the sandbox's deadline, which `CommandWatchWorker`
    enforces on a 15-second check so that an extension can move it.
15. **Docker and OCI images on Linux** (Harbor). Linux templates ship
    without Docker, so Harbor installs it in every sandbox (about 15 s), and
    the guest kernel has neither nf_tables nor the iptables `raw` table, so
    `dockerd` starts only with legacy iptables and
    `DOCKER_INSECURE_NO_IPTABLES_RAW=1`. A template with Docker, those
    kernel modules, or a create that boots a task's OCI image directly would
    remove the setup. Docker keeps its images on the workspace disk, so
    container tasks also need large workspaces (gap 12).
16. **A writable artifacts location on macOS** (Deep Agents, Harbor). `/` is
    a sealed read-only volume, even for root, so frameworks that write to
    fixed root paths need adapter remapping: Deep Agents' `/large_tool_results/`
    and `/conversation_history/` map to `/tmp/deepagents`, and Harbor uses
    synthetic firmlinks. A documented writable scratch root would remove both.
17. **Idempotent lifecycle calls** (Deep Agents). `pause` answers 409
    `invalid_state` when the server's idle pause got there first, and any
    request answers 409 `account_busy` while another request holds the
    account's sandboxes, which a busy account hits often. Pausing a paused
    sandbox could answer its record, and the account lock could wait longer
    before refusing; the Deep Agents backends retry both today.
