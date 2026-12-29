---
{
  "title": "tuist.toml",
  "titleTemplate": ":title · References · Tuist",
  "description": "Reference for the tuist.toml configuration file format."
}
---

# tuist.toml {#tuist-toml}

`tuist.toml` is a build-system agnostic configuration file and an evolution of `Tuist.swift`. Unlike `Tuist.swift`, it does not require Swift, making it usable across any platform and build system. It is ideal for environments where Swift is not available, such as Linux-based CI runners, or when you only need to configure server-related settings without a full `Tuist.swift` manifest.

Tuist looks for `tuist.toml` by traversing the directory hierarchy upward from the current working directory, stopping at the first match. This means you can place it at the root of your project and run Tuist commands from any subdirectory.

## Supported keys {#supported-keys}

| Key | Type | Required | Default | Description |
| --- | --- | --- | --- | --- |
| `project` | `String` | Yes | — | The full handle of your project (e.g. `"tuist/tuist"`). |
| `url` | `String` | No | `https://tuist.dev` | The URL of the Tuist server. |

### Network {#network}

The `[network]` table configures how Tuist makes outbound HTTP connections.

| Key | Type | Required | Default | Description |
| --- | --- | --- | --- | --- |
| `proxy` | `Boolean` | No | `true` | When `true`, Tuist uses the proxy defined by `HTTPS_PROXY`/`HTTP_PROXY` when present. See the <.localized_link href="/guides/integrations/http-proxy">HTTP proxy guide</.localized_link>. |
| `ca_certificate` | `String` | No | — | Path to a PEM or DER CA certificate bundle to trust on top of the system root store, for example for a self-hosted server that uses a private CA. The `TUIST_CA_CERTIFICATE` environment variable takes precedence. See <.localized_link href="/cli/debugging#trusting-a-custom-ca-certificate">trusting a custom CA certificate</.localized_link>. |

### Sandbox {#sandbox}

The `[sandbox.macos]` table prepares the <.localized_link href="/guides/features/sandboxes#ready-macs">ready Macs</.localized_link> agents create for the repository. Tuist reads it from the `tuist.toml` at the root of the repository's default branch on GitHub or GitLab, so it takes effect once merged.

| Key | Type | Required | Default | Description |
| --- | --- | --- | --- | --- |
| `prebuild` | `String` | No | — | Executable, relative to the repository root, that a builder Mac runs in the default branch's clone before saving the snapshot the repository's Macs boot from. |
| `boot` | `String` | No | — | Executable, relative to the repository root, that each of the repository's Macs runs as its user before its first command after a cold boot. |
| `xcode` | `String` | No | — | Exact <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> version, such as `"27.2"`, that the repository's Macs and prebuilds use when they name none. Without it they use the default Xcode. |
| `os` | `String` | No | — | <.localized_link href="/guides/features/sandboxes#macos-version">macOS release</.localized_link>, such as `"macos-26"`, that the repository's Macs and prebuilds run when they name none. Without it they run the macOS the Xcode's image is on. |

A pair of `xcode` and `os` that Tuist doesn't offer is <.localized_link href="/guides/features/sandboxes#repository-toolchain">refused</.localized_link> when a Mac or a prebuild is created for the repository. How often Tuist runs a new prebuild isn't set here: every prebuild is billed, so the account picks a <.localized_link href="/guides/features/sandboxes#prebuild-schedule">schedule in project settings</.localized_link>.

## Example {#example}

```toml
project = "tuist/tuist"
url = "https://tuist.dev"

[network]
proxy = true
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"

[sandbox.macos]
prebuild = "scripts/sandbox-prebuild"
boot = "scripts/sandbox-boot"
xcode = "27.2"
os = "macos-26"
```

## Configuration precedence {#configuration-precedence}

When the same setting is defined in multiple places, Tuist resolves it using the following precedence order (highest to lowest):

1. **CLI flags**
2. **Environment variables**
3. **Tuist.swift**
4. **tuist.toml**
5. **Defaults**

