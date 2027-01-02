# Sandbox commands

`tuist sandbox` manages an account's sandboxes through the sandbox API.

- Keep list, show, analytics, pause, resume, archive and delete aligned with the
  public API and MCP contract in `server/lib/tuist/sandboxes/query.ex` and
  `schemas.ex`; create and exec use the API directly (MCP has its own `create_sandbox` and command tools over the same `Query` and `Commands`). Change server
  schemas and regenerate OpenAPI; never edit generated files.
- The server enforces roles (members and `account:sandboxes:write` tokens reach
  every sandbox, but only administrators run commands in or upload to one that
  serves an integration, or one whose creator holds cache access the caller
  lacks, answered 403 `forbidden`; read-only viewers none); the CLI does not check them. `--account` overrides the project
  full-handle account.
- `exec` joins the arguments after `--` with spaces and the server runs them with
  `bash -l`; it streams stdout and stderr and exits with the command's exit status
  (`ExitCode`), without an error message. `--json` buffers the output and prints
  `status`, `exit_code`, `stdout` and `stderr` once. Pausing a sandbox that is
  already paused succeeds. Deleting requires `--yes`.
- An error status whose body is not the server's `{"message": …}`, such as a
  proxy's error page, reports the status, not the generated client's decoding error.
- The server's error bodies carry a stable `code` (`Query.error/1`), which
  `SandboxServerError` keeps beside the message; branch on it, never on the
  message, and keep working with servers that send none. `create` retries
  `fleet_busy` only with `--wait-timeout` (up to an hour), starting attempts
  at least 30 seconds apart (each already waits 25 seconds on the server, so
  about two a minute against the account's 10), none past the deadline, and
  then fails with the last `fleet_busy`. Every other error is final: a create
  is not idempotent. The reason goes to stderr about once a minute.
  `tuist_mac_start` (`.amp/plugins/tuist-mac.ts`) waits 5 minutes this way;
  MCP `create_sandbox` keeps the server's 25 seconds for tool-call limits.
- `create --lifetime-minutes` and `extend` take whole minutes (5–1440) and send
  `lifetime_seconds`; the server ends an expired sandbox hard (cancels its
  commands, pauses and archives it). Sandboxes without a lifetime (Amp Orbs,
  Claude sessions, servers before lifetimes) send no `expires_at`, so show
  and list treat it as optional.
- `create --persistent` (Linux only, refused with `--lifetime-minutes`) sends
  `persistent: true` and no lifetime; the server sleeps the sandbox in the
  archive tier when idle and never deletes it for inactivity, unless
  `--retention-days` (1–3650, only with `--persistent`) sends `retention_days`,
  after which many days asleep the server deletes it. `show` prints both when
  the server sends them.
- Show the dashboard `status` and fall back to `state` for servers that do not
  send it. `status` and `bucket` are open strings: never switch on them exhaustively.
- `tuist simulator` (`SimulatorCommand`, `SandboxCommandService+Simulators`) drives
  cloud simulators by their ID through `SimulatorsService`
  (`/sandboxes/simulators`, mirroring `server/lib/tuist/sandboxes/simulators.ex`
  and its MCP tools); the server picks the Mac, device set and device, so the
  CLI never sends them. Its errors are `SandboxesServiceError`s. Apps reach a
  simulator only from the caller's side: `install --preview` or a local .app
  (packed as a gzipped tar like `cp`) or .zip, uploaded through
  `.../simulators/:id/uploads`, never a path on the Mac. `--preview` (on
  `install` and `create`) takes an ID or, like `tuist run`, a dashboard link,
  whose host is the server and whose account applies unless `--account` is passed.
  The simulator ID is an optional first positional (`SimulatorID`) that falls
  back to `TUIST_SIMULATOR_ID`. A command's other positional (`install`'s app,
  `open-url`, `type`, `fill`, `key`, `button`, `rotate`) is optional too and settled in
  `validate()` with `other = try simulator.resolve(other)`: a lone value that
  is not a UUID is that argument. So keep those arguments `String?` and parse
  them in `validate()`; a typed one would never receive a lone value.
  Options that take negative numbers (`location --latitude`, `--point`) parse
  with `.unconditional` (`.unconditionalSingleValue` for arrays), or
  ArgumentParser reads `-33.8` as a flag.
  `--then-describe-ui` (`ThenDescribeUI`, on every input) and `describe-ui --short`
  print the server's `screen` as JSON, whose shape `Tuist.Sandboxes.DeviceActions` owns.
- `simulator open` (`SimulatorWindow`, macOS only) calls `openSimulatorView` and shows simstream's
  WebSocket (`infra/simstream/README.md`) in an AppKit window: VideoToolbox decodes the H.264 into
  IOSurfaces set as layer contents (AVSampleBufferDisplayLayer showed nothing for these untimed frames
  on macOS 27), and mouse and keys go back as simstream's JSON input. `NSApplication.run()` runs inside
  a main-actor job and so holds the main dispatch queue: deliver anything to the window through the
  main run loop (`onMain`), never `DispatchQueue.main` or a `@MainActor` task. A dropped socket reopens
  the view for a fresh access token, five times in a row at most. Opening a paused simulator restores it; while
  that outlasts the server's 45-second wait it answers `simulator_resuming`, and the CLI repeats the request until
  the simulator is ready or the restore failed (`waitingForRestore`, 15 minutes at most). `--json` prints the view instead,
  and is the only form off macOS. The window opens before the view does, with a spinner until the first
  frame, and draws the device's frame from Xcode's DeviceKit chrome (`DeviceChrome`, read from the device
  type's `capabilities.plist` and `chrome.json`), or else from the view's `frame` (`DeviceChrome.drawn`, the
  dashboard's `Tuist.Sandboxes.DeviceFrame`), as for an Android emulator or a Mac without Xcode. An Android
  emulator's window has the dashboard's Android controls: Back (⌘⌫), Home and App Switcher, and no Rotate or
  Shake, which emuview rejects.
  `simulator create --open` opens it after the create. The window copies Simulator.app: a clear window
  whose content is the device's frame under a title bar (`TitlebarBackdropView` draws its material) with the
  device and runtime on the left and Home, Save Screen, Record Screen and Rotate as a trailing titlebar
  accessory, since toolbar items fold into an overflow menu on a window as narrow as the device. The Device
  menu presses Home and Lock, rotates, shakes, opens the app switcher, saves a screenshot, records the
  screen and shows stream stats, with Simulator.app's shortcuts; menu shortcuts are tried before a Cmd key
  goes to iOS. A screenshot flashes the screen; it and a finished recording slide a thumbnail
  (`CaptureThumbnailView`) into the window's corner that opens or drags the file. `SimulatorScreenRecorder`
  re-encodes the decoded frames to a `.mov` on the Desktop, since simstream's key frames are up to 10 s apart.
  simstream's framebuffer stays portrait, so `RotatingView` turns the whole device by the orientation simstream sends and AppKit maps
  clicks back. `SimulatorAppIdentity` names the process "Tuist
  Simulator" and sets the Tuist app's icon before AppKit starts, since the `tuist` executable has no bundle.
- `sandbox screen` calls `openSandboxView` (`POST .../sandboxes/:id/view`, the dashboard's Screen tab and
  MCP `open_sandbox_view`, behind the account's `sandbox_desktop_view` flag) and shows a macOS sandbox's
  whole screen in `SimulatorWindow`'s `desktop` mode: simstream's `display` stream with no device frame,
  device menu items or rotation, the window shaped like the stream, and Save Screen and Record Screen
  only. Input is the Display protocol in `infra/simstream/README.md`, sent as the dashboard's
  `DesktopScreen.js` sends it: mouse (left, right, middle, and moves without a button through a tracking
  area), scroll wheel, printable characters as `text`, other keys as HID usages including both Command keys
  and F1-F12, Cmd+V as `paste`. Command goes to the Mac, so the Screen menu's items take no shortcuts and
  only Cmd+W, Cmd+Q, Cmd+M and Cmd+H stay local; AppKit sends no key up for a key pressed with Command, so
  that key goes down and up at once. Keys still down when the window stops being key are released.
  `--json` prints the view and is the only form off macOS.
- Test through the generated Xcode workspace and Swift Testing, not SwiftPM.
- There is no `setup` command: a repository's ready-Mac setup is committed to
  its `tuist.toml` (`[sandbox.macos]`), which the server reads. `prebuilds`
  goes through `PrebuildsService` and mirrors the MCP prebuild
  tools. `create --repository` implies macOS like `--xcode` and `--os`
  (`os_version`, the macOS release next to the Xcode, which `prebuilds
  create` takes too; without either, the server uses the pair the
  repository's `[sandbox.macos]` pins);
  `tuist_mac_start` passes the worktree's github.com `origin` and drops the flag
  for CLIs that predate it.
- `snapshots` goes through `SandboxSnapshotsService` and mirrors the MCP
  `*_sandbox_snapshot(s)` tools. `create --snapshot` sends no `platform` and
  refuses the flags a snapshot fixes (`platform`, `xcode`, `os`, `repository`,
  `template`, `workspace-gb` and the egress options), as the server does.
- `egress set|open|log` (`SandboxEgress`) mirror MCP `update_sandbox_egress` and
  `get_sandbox_egress_log`; `set --policy` sends `egress_policy`. A create
  without egress options sends neither `egress` nor `egress_policy`, so the
  server applies the account's default policy. `open` calls `DELETE .../egress`:
  the generated client leaves a nil body field out instead of sending `null`, so
  it can't ask `PUT` to open. `log` prints the `set` command for the server's
  `suggested_egress`. `egress policies` mirrors the MCP
  `*_sandbox_egress_polic(y|ies)` tools.
- `exec`, `sync`, `cp` and `screenshot` go through the commands API (`SandboxRemote`):
  a command starts detached and its ND-JSON log stream resumes from the last
  byte offsets after a drop, a 5xx or a mid-stream `error` line, giving up after
  15 minutes without progress; a 404 ends it at once. `exec` starts with
  `wait_seconds` (`startWaitSeconds`, 5): when the start answers `complete`,
  its `stdout`, `stderr` and exit are the whole result and no log stream
  opens, saving a round trip (about 0.3 s from New Zealand); otherwise the
  stream continues from the offsets it answered. Servers without the field
  ignore it and answer at once. Starting a command and
  stdin writes wait through 503s while CI holds a shared macOS host, and are sent
  again after a 5xx or transport error: a proxy 502 can hide an answer whose
  effect happened, so each start carries an `id` the CLI picks and each stdin
  write the `offset` it continues, which the server uses to act once. Never
  retry them without those. A 503 whose code says waiting won't help
  (`host_replaced`, `archive_unavailable`, `snapshot_not_saved`, and
  `archived_image_downloading`, `archived_image_no_room` and
  `archive_restore_failed`, which take 10 minutes or more and whose
  messages ask not to retry in a loop) is final.
  Retries come within 5 seconds: the server already
  waits up to 25 seconds for the host in each start. While they wait, the
  server's reason is repeated on stderr about once a minute. `exec` exits
  with the command's status (124 on timeout, 130 when cancelled) and cancels it
  on SIGINT/SIGTERM. `exec --wait <seconds>` stops following at that deadline and
  leaves the command running (it starts no new start attempt past it, and drops a
  log read mid-request, which is safe), then exits 75 with the `--attach <command-id>
  --stdout-offset … --stderr-offset …` command that continues it, or, with `--json`,
  `status: running` and those values: agents' tool calls have time limits, so they
  run builds in the foreground this way instead of backgrounding and polling.
  `exec --background` (persistent sandboxes only, refused with `--timeout`,
  `--wait` and `--attach`) sends `background: true` and returns once the start
  answers the command still running, printing the `--attach … --wait 30`
  command that follows it (a plain attach would cancel the server on Ctrl-C);
  `expose --wake/--no-wake` sends `wake`; without either the setting stays.
  Progress notes go to stderr, never stdout. The synchronous
  `POST .../exec` endpoint stays in the API; the CLI no longer uses it.
- `cp` takes `<sandbox-id>:<path>` on exactly one side (only a UUID before the
  colon counts) and follows `cp -r`: into an existing directory or one written
  with a trailing `/` (created), otherwise to that path, replacing it. Both directions move a gzipped tar with
  `COPYFILE_DISABLE=1` and place it with a rename from a scratch directory next
  to the destination.
- `screenshot` (`SandboxScreenshot`) runs one command that captures with
  `xcrun simctl io <device> screenshot` (default `booted`) or `screencapture -x`
  and prints the PNG as base64, so nothing stays in the sandbox. It exits 3 off
  macOS and 4 when no matching simulator is booted (checked first: simctl only
  fails after a long wait), which become typed errors. MCP's
  `get_sandbox_screenshot` (`Tuist.Sandboxes.Devices`) returns a scaled JPEG
  with the same checks; keep the two scripts' device matching in step.
- `port-forward` (`SandboxPortForward`) listens on `127.0.0.1` (`PORT` or
  `LOCAL:SANDBOX`, local `0` picks a free port) and carries each accepted
  connection as a stream of one shared WebSocket to
  `GET .../sandboxes/:id/ports/:port/tunnel` (`SandboxPortTunnel`,
  `TuistWeb.SandboxPortTunnelWebSock`): a new connection then costs one round
  trip instead of a new WebSocket's handshakes, about 0.9 s from New Zealand
  (2026-12-08). The server stops opening streams on a tunnel after 10 minutes
  (`tunnel_expired`), so access changes reach new connections, and the CLI
  opens another, with a fresh bearer token, so a long forward outlives one
  token. A server without tunnels answers 404, and each connection then opens
  its own WebSocket to `GET .../ports/:port/connect`, whose binary frames carry
  that connection. Reverse forwards claim their connections the same way. A
  stream, like a WebSocket, has no half close, so either side's end of stream
  closes both. It refuses sandboxes other than macOS and
  Linux before listening (reverse forwards: other than macOS); the server
  answers `ports_unsupported` for them and for hosts and nodes without a port
  relay. Linux has no resumable sessions, so its 101 names none. It runs until interrupted.
  `-R SANDBOX_PORT:HOST:PORT` forwards the other way, like `ssh -R`: one
  WebSocket to `.../ports/:port/listen` carries newline-delimited JSON
  (`listening`, then `connection` with an ID per guest connection), and each
  announced connection is dialed to the target from this machine and claimed
  with `.../ports/:port/connect?connection=<id>`. The sandbox never picks a
  destination. A dropped listen is reopened, up to five failures in a row.
  Each forwarded connection (both directions) asks for a resumable session
  (`?session=new`). When the 101 names one (`x-tuist-port-session`), frames
  carry the host's records
  (`SandboxForwardRecord`, specified in tart-kubelet's `sessions.go`) and a
  dropped WebSocket, such as on a server deploy, is replaced with
  `?session=<id>` for up to 55 s. On a tunnel whose 101 carries
  `x-tuist-tunnel-features: early-data`, a new session's stream sends its
  resume record and local bytes right after `O` (`"early": true`) instead of
  waiting for `S` and the host's resume record, so a request costs one round
  trip less; both sides start at offset 0. A host without sessions answers
  `sessions_unsupported` and the stream opens again without early bytes. A
  tunnel that drops before an early stream's answer ends that connection,
  since its bytes may have reached the guest and it has no session to resume.
  Otherwise a dropped WebSocket is replaced with
  `?session=<id>` for up to 55 s; `SandboxForwardSession` keeps the local bytes
  the sandbox has not acknowledged so nothing is lost or repeated. Without the
  header (an older server or host) the frames carry raw bytes as before.
  Every forward WebSocket goes through `SandboxWebSocket`: `URLSessionWebSocketTask`
  on macOS, and on Linux a SwiftNIO client (TCP, environment-proxy CONNECT with
  basic auth and `NO_PROXY`, NIOSSL with `TUIST_CA_CERTIFICATE` and the key
  deny, then the HTTP/1.1 upgrade). FoundationNetworking's WebSocket spun a core
  per open socket and failed sends past 64 KiB buffered (2026-12-03: 1-2 MB/s);
  the NIO client carried 20-28 MB/s at under 35% of a core on staging. Do not add
  `.socketOption(.tcp_nodelay)` to its bootstrap: that sets `SOL_SOCKET` option 1,
  which is `SO_DEBUG`, and fails every connect with `EACCES` for unprivileged
  processes. `ClientBootstrap` already sets `.tcpOption(.tcp_nodelay)`.
- `sync` (`SandboxSync`) mirrors the worktree's non-ignored files one way, file
  by file, like Amp's Mac satellites, to `$HOME/work/<name>` by default, where
  `<name>` comes from the `origin` remote's URL (else the directory's): a
  Claude Code macOS repository snapshot clones there, and Xcode keys
  DerivedData by that path; the sandbox needs no Git or repository
  access. Git only lists and hashes files locally, through a scratch index under
  `<git-dir>/tuist-sync` so the user's staging area is untouched. Each sync's
  manifest is saved there by its hash, and the sandbox records the hash it holds
  under `$HOME/.tuist-sync/`, so the next sync uploads only files whose content
  or mode changed, plus the paths that left. Ignored files the sandbox created
  stay. When the sandbox's hash is unknown locally, changes mid-sync, or its
  copy lost files it was sent (such as a deleted copy), everything is sent with
  the full path list. One stdin-attached command probes
  and applies, so the sandbox cannot pause between them; a bundle over one
  stdin write goes through a presigned upload (`POST .../uploads`), and stdin
  remains the fallback for servers without it. Changes of at least two shards'
  worth (`SandboxSync.shardBytes` each, at most one per core and 8), such as a
  first sync, are split into consecutive runs of files, each a plain
  `tar -czf` (stock macOS has no zstd) compressed and uploaded in parallel;
  the paths go first, and each shard's URL goes on stdin as soon as it is
  uploaded, so the sandbox streams it into `tar` while the others are still
  being compressed or uploaded.
- `tuist exec` (`ExecCommand`, `SandboxCommandService.run`) is `sync`, `exec` and `cp` in one: it syncs the worktree
  of the working directory (or `--path`) and runs the command in the matching directory under the sync's `root`.
  Without `--sandbox` it creates one and deletes it at the end, after a failure and on SIGINT/SIGTERM too (`exec`'s
  `afterInterrupt`), unless `--keep`; a sandbox named with `--sandbox` (ID or exact name) is never deleted.
  `--copy-back` paths are relative to that directory and run after a failure too; a copy-back error fails the run only
  when the command succeeded. Notes go to stderr, so stdout is the command's. Unlike `sandbox exec`, it shell-quotes
  each argument when there are several (`ExecCommand.shellLine`), so `--grep "login flow"` stays one word; a single
  argument is a shell line and is sent as is.
- Take over SIGINT/SIGTERM in `SandboxCommandService` only through `onInterrupt`, which pushes an action on
  process-wide signal sources. Never create and cancel `DispatchSource` signal sources per step: on Linux,
  libdispatch installs its handler only for a signal's first source, so a second `signal(_, SIG_IGN)` leaves the
  signal ignored and the interrupt is lost.
- `ssh-config` prints rules offline and requires OpenSSH 10.0 to expand `%n` in `User`. Keep `Host *+*.<host>` (`User +%n`) before `Host *.<host>` (`User %n`): OpenSSH uses the first matching user. The leading `+` tells `infra/sandbox-ssh` to strip one host suffix from a qualified shortcut, never from a literal `account+sandbox` username.
