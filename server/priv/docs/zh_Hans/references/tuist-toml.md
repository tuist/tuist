---
{
  "title": "tuist.toml",
  "titleTemplate": ":title · 参考资料 · Tuist",
  "description": "tuist.toml 配置文件格式参考。"
}
---

# tuist.toml {#tuist-toml}

`tuist.toml` 是一个与构建系统无关的配置文件，也是 `Tuist.swift` 的演进版本。与 `Tuist.swift` 不同，它不需要 Swift，因此可以在任何平台和构建系统上使用。它非常适合无法使用 Swift 的环境，例如基于 Linux 的 CI 运行器，或者当你只需要配置服务器相关设置而不需要完整的 `Tuist.swift` 清单时。

Tuist 通过从当前工作目录向上遍历目录层次结构来查找 `tuist.toml`，并在找到第一个匹配项时停止。这意味着你可以将其放在项目根目录，并从任何子目录运行 Tuist 命令。

## 支持的键 {#supported-keys}

| 键 | 类型 | 必填 | 默认值 | 描述 |
| --- | --- | --- | --- | --- |
| `project` | `String` | 是 | — | 项目的完整 handle（例如 `"tuist/tuist"`). |
| `url` | `String` | 否 | `https://tuist.dev` | Tuist 服务器的 URL。 |

### 网络 {#network}

`[network]` 表配置 Tuist 如何建立出站 HTTP 连接。

| 键 | 类型 | 必填 | 默认值 | 描述 |
| --- | --- | --- | --- | --- |
| `proxy` | `Boolean` | 否 | `true` | 当为 `true` 时，Tuist 使用 `HTTPS_PROXY` 定义的代理/存在时使用 `HTTP_PROXY`。请参阅 <.localized_link href="/guides/integrations/http-proxy">HTTP 代理指南</.localized_link>. |
| `ca_certificate` | `String` | 否 | — | 指向 PEM 或 DER CA 证书包的路径，用于在系统根存储之上添加信任，例如用于使用私有 CA 的自托管服务器。`TUIST_CA_CERTIFICATE` 环境变量具有更高优先级。请参阅<.localized_link href="/cli/debugging#trusting-a-custom-ca-certificate">信任自定义 CA 证书</.localized_link>. |

### 沙盒 {#sandbox}

`[sandbox.macos]` 表用于准备 <.localized_link href="/guides/features/sandboxes#ready-macs">就绪 Mac</.localized_link> 代理为仓库创建的环境。Tuist 从 GitHub 或 GitLab 上仓库默认分支根目录的 `tuist.toml` 中读取它，因此合并后即刻生效。

| 键 | 类型 | 必填 | 默认值 | 描述 |
| --- | --- | --- | --- | --- |
| `prebuild` | `String` | 否 | — | 相对于仓库根目录的可执行文件，由构建器 Mac 在默认分支的克隆中运行，然后保存仓库的 Mac 从中启动的快照。 |
| `boot` | `String` | 否 | — | 相对于仓库根目录的可执行文件，由仓库的每台 Mac 以其用户身份在冷启动后的第一条命令之前运行。 |
| `xcode` | `String` | 否 | — | 仓库的 Mac 和预构建在未指定时使用的确切 <.localized_link href="/guides/features/sandboxes#xcode">Xcode</.localized_link> 版本，例如 `"27.2"`。如果不指定，则使用默认 Xcode 版本。 |
| `os` | `String` | 否 | — | <.localized_link href="/guides/features/sandboxes#macos-version">macOS 版本</.localized_link>，例如 `"macos-26"`，当仓库的 Mac 和预构建未指定版本时，将运行此版本。若未指定，它们将运行 Xcode 镜像所在的 macOS 版本。 |

当为仓库创建 Mac 或预构建时，如果 `xcode` 和 `os` 的组合不是 Tuist 提供的，则会被<.localized_link href="/guides/features/sandboxes#repository-toolchain">拒绝</.localized_link>。Tuist 运行新预构建的频率不在此处设置：由于每个预构建都会计费，因此账户需选择<.localized_link href="/guides/features/sandboxes#prebuild-schedule">项目设置中的调度计划</.localized_link>.

## 示例 {#example}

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

## 配置优先级 {#configuration-precedence}

当同一设置在不同位置定义时，Tuist 将按以下优先级顺序（从高到低）进行解析：

1. **CLI 参数**
2. **环境变量**
3. **Tuist.swift**
4. **tuist.toml**
5. **默认值**

