# ssh tuist.run

An SSH server that lets members reach their sandboxes with plain `ssh` and
the public keys on their Tuist profile (Settings > Authentication > SSH
keys), without the Tuist CLI.

```
ssh tuist.run                 # lobby: ls, new, ssh <id>, whoami (add --json)
ssh tuist.run ls --json       # one lobby command, then exit
ssh <account>@tuist.run       # the account's newest running, else paused, sandbox
ssh <id prefix>@tuist.run     # that sandbox (at least 4 hex characters)
ssh abcd@tuist.run make test  # a command instead of a shell; its exit code is ssh's
```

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

A key no profile holds gets in through keyboard-interactive only to be told
its fingerprint and where to add it; it reaches nothing else.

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
  to the guest's own sshd as `admin` with that key. The guest image must have
  Remote Login on.

## Deploying

Values are under `sandboxSsh` in the Tuist chart (off by default). It needs
`host` (what help text names), and `hostKeySecretName`: a Secret whose
`ssh_host_ed25519_key` holds the OpenSSH private host key every replica
shares (`ssh-keygen -t ed25519 -N '' -f ssh_host_ed25519_key`). Rotating it
makes every client warn about a changed host key. Enabling it also opens
sandboxd's direct endpoint on Linux sandbox nodes to the gateway alone. Point
the host's DNS at the LoadBalancer Service, DNS only (Cloudflare's proxy does
not carry SSH).

## Testing

```
GOWORK=off go test -race ./...
```

The tests run the gateway against a fake control endpoint and a fake
`/v1/pty`, with an in-process SSH client.
