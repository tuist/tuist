# ssh tuist.run

An SSH server that lets members reach their sandboxes with plain `ssh` and
the public keys on their Tuist profile, without the Tuist CLI.

```
ssh tuist.run                 # lobby: ls, new, ssh <id>, whoami, ssh-key (add --json)
ssh tuist.run ls --json       # one lobby command, then exit
ssh <account>@tuist.run       # the account's newest running, else paused, sandbox
ssh <name>@tuist.run          # the sandbox with that name, such as brisk-otter
ssh <id prefix>@tuist.run     # that sandbox (at least 4 hex characters)
ssh abcd@tuist.run make test  # a command instead of a shell; its exit code is ssh's
ssh tuist.run new --repository tuist/app   # a Mac with the repository cloned and prebuilt
ssh -A abcd@tuist.run         # macOS: forward the member's SSH agent into the session
ssh tuist.run ssh-key add < ~/.ssh/other.pub   # added at once
ssh tuist.run ssh-key rm <fingerprint or name>
```

The first `ssh tuist.run` with a key no profile holds prints a one-time link
(`https://tuist.dev/auth/ssh/<code>`) and waits up to ten minutes. The member
opens it, signs in with a session that meets their organizations' SSO and
two-factor rules, checks the code, fingerprint and connecting address, and
confirms; the same SSH session then continues into the lobby. Keys can also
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
organization tightening SSO or two-factor (against the sign-in that added the
key) takes effect on the next call. Access follows the API's rules:
sandboxes enabled for the account, `:sandboxes_write`, and
`Ports.authorize/2` inside it. Open sessions recheck every two minutes, which
also keeps the sandbox from the idle pause, and close on a refusal.

A key no profile holds is answered with partial success, which x/crypto
grants only after the client's signature verifies, so only the holder of the
private key reaches the link flow (keyboard-interactive then completes the
handshake). Its session can only start a link (`link_start`, rate limited per
address) and poll it (`link_status`); it reaches nothing until a signed-in
member adds the key. Only the SHA-256 hash of the link code is stored.

`ssh-key add` from the lobby adds the key at once (as exe.dev does): the new key takes the sign-in record of the key the session signed in
with, so every connection checks it against the organizations' SSO and
two-factor rules exactly as that key, and the member gets the usual "SSH key
added" email. It outlives the key that added it until the member removes it.

## Where sessions go

- **Linux:** the server resumes the sandbox and asks its node for a
  single-use PTY ticket (`open_pty`); the gateway opens `GET /v1/pty` on
  sandboxd's direct endpoint with it, and sbx-agent runs a login shell or the
  command on a guest terminal as `user`. SSH `pty-req`, `window-change`,
  `signal`, data and EOF become PTY frames; the exit frame becomes
  `exit-status`.
- **macOS:** the server resumes the sandbox, authorizes an Ed25519 key the
  gateway made for this session in the guest's `~/.ssh/authorized_keys` with
  a ten-minute `expiry-time` (via exec; later sessions prune expired ones),
  and admits a relay connection to the guest's port 22. The gateway signs in
  to the guest's own sshd with that key as the user the server names (the
  user sandbox commands run as; `admin` from servers that name none). The
  guest image must have Remote Login on.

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
