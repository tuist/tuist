# ssh tuist.run

An SSH server that lets members reach their sandboxes with plain `ssh` and
the public keys on their Tuist profile, without the Tuist CLI.

```
ssh tuist.run                 # lobby: ls, new, ssh <id>, whoami, ssh-key (ls, rm)
ssh tuist.run ls --json       # one lobby command, then exit
ssh <account>@tuist.run       # the account's newest running, else paused, sandbox
ssh <name>@tuist.run          # the sandbox with that name, such as brisk-otter
ssh <id prefix>@tuist.run     # that sandbox (at least 4 hex characters)
ssh abcd@tuist.run make test  # a command instead of a shell; its exit code is ssh's
ssh tuist.run new --repository tuist/app   # a Mac with the repository cloned and prebuilt
ssh -L 3000:localhost:3000 abcd@tuist.run  # forward a port of the sandbox
ssh -A abcd@tuist.run         # macOS: forward the member's SSH agent into the session
ssh tuist.run ssh-key rm <fingerprint or name>
```

The first `ssh tuist.run` with a key no profile holds prints a one-time link
(`https://tuist.dev/auth/ssh/<code>`) and waits up to ten minutes. The member
opens it, signs in with a session that meets their organizations' SSO and
two-factor rules, checks the code, fingerprint and connecting address, and
approves. Approving adds nothing yet: the page shows a confirmation code the
member types into the waiting terminal (`link_confirm`), and only then is the
key added, so a link someone else started and forwarded never puts their key
on the approver's profile. Five wrong codes end the request, and an approval
leaves the terminal at least five minutes to type the code. The same SSH
session then continues into the lobby. Keys can also
be added and removed under Settings > Authentication > SSH keys.

`ssh <name>.tuist.run` works too with the rule `tuist sandbox ssh-config`
prints (`Host *.tuist.run`, `HostName tuist.run`, `User %n`, OpenSSH 10.0 or
later): SSH doesn't send the hostname the client typed, so the rule sends it
as the user, and the gateway drops the `.tuist.run` suffix (`SSH_HOST`).

OpenSSH always sends a username, the local one by default, so a user that is
neither an account the member reaches nor an id prefix opens the lobby.

## Trust

The gateway holds no member credential. Its PublicKeyCallback sends the
offered key to Phoenix (`POST /_internal/sandboxes/ssh`, authenticated by a
projected ServiceAccount token with audience `tuist-sandbox-ssh`), and every
later call names that key again, so `Tuist.Sandboxes.SSH` rechecks it each
time: removing a key, deactivating the user, leaving the organization or the
organization tightening SSO or two-factor takes effect on the next call.
For a protected workspace, use `ssh <workspace>+<sandbox>@tuist.run` or
`login <workspace>` in the lobby. The gateway sends the SSH handshake's
session ID with every operation on the connection. The browser shows a
one-time code only to the key owner after workspace sign-in. Entering it
in the requesting terminal confirms that transport, key and membership for
up to eight hours, subject to the browser session remaining valid.
Access follows the API's rules:
sandboxes enabled for the account, `:sandboxes_write`, and
`Ports.authorize/2` inside it. Open sessions recheck every two minutes, which
also keeps the sandbox from the idle pause. A refusal ends the session. Three
consecutive transient errors or eight minutes without a successful check also
close the shell or forward, even if the control endpoint stops responding.

A key no profile holds is answered with partial success, which x/crypto
grants only after the client's signature verifies, so only the holder of the
private key reaches the link flow (keyboard-interactive then completes the
handshake). Its session can only start a link (`link_start`, rate limited per
address), poll it (`link_status`) and confirm it (`link_confirm`); it reaches
nothing until a signed-in member approves and the terminal types the code the
page showed. Only the SHA-256 hashes of both codes are stored.

Keys are added only in the browser, with a fresh sign-in. The lobby lists and
removes keys but does not add them: a key that could add keys would let one
mistaken approval outlive the key's removal.

The gateway logs each handshake failure, session start (address, handle, key
fingerprint, target) and end, and each `ssh -L` connection it refused (with the
reason) or closed (with how long it was open); the server logs link starts,
approvals, wrong confirmations and key additions and removals.

## Limits

All members' control calls come from the gateway's few Pod addresses, so the
server limits each caller, not each peer: 600 calls a minute per key, and 600
sign-ins a minute per client address, since anyone can offer any key.
Keepalives don't count: hitting a rate limit must not interfere with access checks. Only
failed gateway sign-ins count per peer address. One client connection holds at
most 64 `ssh -L` connections at once (`maxForwards`).

When Kubernetes cannot review the gateway's token, the server answers 503.
The gateway treats this as a transient failure subject to the same limits above.

## Where sessions go

- **Linux:** the server resumes the sandbox and asks its node for a
  single-use PTY ticket (`open_pty`); the gateway opens `GET /v1/pty` on
  sandboxd's direct endpoint with it, and sbx-agent runs a login shell or the
  command on a guest terminal as `user`. SSH `pty-req`, `window-change`,
  `signal`, data and EOF become PTY frames; the exit frame becomes
  `exit-status`. A command from a client without a terminal (`ssh -T`,
  scripts, tools such as T3 Code) runs on plain pipes instead, as under
  sshd: `X-Tuist-Pty-Pipes: true` keeps stdout and stderr apart and
  byte-exact. A node or guest agent older than that ignores the header and
  uses a terminal, and a sandbox keeps the agent it booted with.
- **macOS:** the server resumes the sandbox, authorizes an Ed25519 key the
  gateway made for this session in the guest's `~/.ssh/authorized_keys` with
  a ten-minute `expiry-time` (via exec; later sessions prune expired ones),
  and admits a relay connection to the guest's port 22. The gateway signs in
  to the guest's own sshd with that key as the user the server names (the
  user sandbox commands run as; `admin` from servers that name none). The
  guest image must have Remote Login on.

`ssh -L` works on both: for each forwarded connection the gateway asks the
server (`forward`) to check the key and the member's access, resume the
sandbox and admit a relay connection to that port, and rechecks access every
two minutes while it is open. Only the sandbox's own `localhost`,
`127.0.0.1` and `::1` can be named, so a sandbox is no way into the network
around it. Linux relay connections end after an hour. `ssh -R`, `ssh -D` to
other hosts, `scp` and `sftp` are refused.

Without a terminal, the gateway's own messages go to stderr, so a program
reading stdout only sees what its command printed.

`ssh -A` forwards the member's agent on macOS only: the gateway asks the
guest's sshd for agent forwarding and carries each `auth-agent@openssh.com`
channel sshd opens to a new one on the member's connection. Linux sessions
are a PTY stream with no channel back to the client, so they say they have
no agent. `new --repository owner/name` implies `--macos` and passes the
repository to the same create the API runs: a repository connected to one
of the account's projects gives a Mac with it in `~/work/<name>`, and any
other gives a bare Mac, which the lobby says.

## Deploying

Values are under `sandboxSsh` in the Tuist chart (off by default). It needs
`host` (what help text and the settings page name; the server shows SSH keys
in settings only where it is set) and `hostKeySecretName`: a Secret whose
`ssh_host_ed25519_key` holds the OpenSSH private host key every replica
shares. Managed installs set `hostKeyGenerated`: External Secrets' SSHKey
generator creates an Ed25519 key in the cluster once, so no person creates
or holds it, and the Secret survives rollbacks, uninstalls and its
ExternalSecret. `hostKeyExternalSecret` syncs it from a 1Password SSH Key
item (`SANDBOX_SSH_HOST_KEY`, field `private key`) instead.
Rotating it makes every client warn about a changed host key. Enabling it
also opens sandboxd's direct endpoint on Linux sandbox nodes to the gateway
alone.

A Hetzner TCP load balancer hides the client's address, which the link rate
limit and confirmation page use, so managed installs turn on the balancer's
PROXY protocol and `proxyProtocol` together: the gateway then refuses a
connection without the header. The Service publishes an origin name under
`tuist.dev` through external-dns (staging: `ssh-origin-staging.tuist.dev`),
and the `tuist.run` name is a hand-made DNS-only CNAME to it in Cloudflare,
as `*.ports.<env>.tuist.run` is (Cloudflare's proxy does not carry SSH).

## Testing

```
GOWORK=off go test -race ./...
```

The tests run the gateway against a fake control endpoint and a fake
`/v1/pty`, with an in-process SSH client.

## Rolling out

For SSH browser confirmation, deploy the migration and compatible server to
every replica first. It retains registration-time checks only for gateways
without transport IDs. Next deploy the gateway and drain all older gateways,
including open transports. Only then deploy personal registration and remove
the legacy reader. Roll back to the compatible server with the new gateway;
older servers cannot redeem confirmations or authorize newly registered keys
for protected workspaces. Keep the additive table until no readers use it.

Deploy the server before a gateway that calls a new operation: `forward`
needs a server that knows it, and an older one refuses each `ssh -L`
connection. Its network policies (gateway to sandboxd's port relay) ship in
the chart.

A server from before the per-caller limits answers every member on a gateway
Pod with 429 once they pass 6,000 calls a minute together. Either side can
deploy first: a gateway without `client_ip` on `authenticate` has its sign-ins
limited per key.

Deploy the gateway before a server that changes the link protocol. A gateway
that predates `approved` and `link_confirm` keeps polling an approved request
until it expires, while a newer gateway works with an older server, which
answers `added` instead.
