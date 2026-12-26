---
{
  "title": "调试",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "了解如何使用日志和网络录制来调试 Tuist 问题。"
}
---
# 调试 {#debugging}

当命令未按预期执行时，Tuist 提供了多种工具来帮助你诊断问题。

> [!WARNING]
> 会话数据可能包含敏感信息，例如文件路径、项目名称以及请求/响应正文。虽然敏感标头（如 Authorization）会被隐去，但在与他人共享会话数据时仍需谨慎。


## 会话数据 {#session-data}

如果命令调用未产生预期结果，你可以通过检查会话数据来诊断问题。CLI 会将日志转发到 [OSLog](https://developer.apple.com/documentation/os/oslog) 以及文件系统。

每次运行时，它都会在 `$XDG_STATE_HOME/tuist/sessions/{uuid}/` 处创建会话目录，其中 `$XDG_STATE_HOME` 取值为 `~/.local/state` （如果未设置环境变量）。你还可以使用 `$TUIST_XDG_STATE_HOME` 来设置 Tuist 专属的状态目录，该目录的优先级高于 `$XDG_STATE_HOME`.

每个会话目录包含：
- **`logs.txt`** - 来自 CLI 会话的文本日志
- **`network.har`** - [HTTP 存档 (HAR)](https://w3c.github.io/web-performance/specs/HAR/Overview.html) 包含会话期间所有网络请求和响应的文件

### 可视化 HAR 文件 {#visualizing-har-files}

HAR 文件记录了会话期间的所有 HTTP 请求和响应，这对于调试服务器通信问题非常有用。你可以使用多种工具打开 HAR 文件：

- **[Proxyman](https://proxyman.io/)**: 一款用于查看和分析 HTTP 流量的原生 macOS 应用。通过“文件”>“导入”导入 HAR 文件。
- **浏览器开发者工具**: Chrome、Firefox 和 Safari 均支持在其“网络”标签页中导入 HAR 文件。
- **[HAR Viewer](http://www.softwareishard.com/har/viewer/)**: 一款基于 Web 的 HAR 文件查看器。

> [!TIP]
> 如需了解有关 Tuist 目录组织方式以及如何配置自定义目录的更多信息，请参阅 <.localized_link href="/cli/directories">目录文档</.localized_link>.


> [!TIP]
> **原始 xcodebuild 输出**
>
> 运行 `xcodebuild` 的命令会使用 xcbeautify 格式化其输出。传递 `--verbose` 以查看未格式化的输出。请参阅 <.localized_link href="/guides/integrations/continuous-integration#xcodebuild-output-formatting">xcodebuild 输出格式化</.localized_link>.

默认情况下，当执行意外退出时，CLI 会输出会话路径。如果没有输出，你可以在上述路径（即最近的会话目录）中找到会话数据。

超过 5 天的会话目录会被自动清理。默认情况下，Tuist 最多保留 50 个非活动会话目录，同时保留当前正在运行的 Tuist 进程所拥有的会话。在共享同一状态目录并运行大量 Tuist 命令的 CI 环境中，你可以通过 `TUIST_SESSION_MAX_SESSIONS`来提高非活动会话上限，例如 `TUIST_SESSION_MAX_SESSIONS=200`. 无效值、零和负值将被忽略，Tuist 将回退到默认值 50。

### 持续集成 {#diagnose-issues-using-logs-ci}

在 CI 等一次性环境中，你可能需要配置 CI 管道以导出 Tuist 会话数据。
导出产物是各项 CI 服务的通用功能，具体配置取决于你所使用的服务。
例如，在 GitHub Actions 中，你可以使用 `actions/upload-artifact` 操作将会话数据作为工件上传：

```yaml
name: Node CI

on: [push]

env:
  TUIST_XDG_STATE_HOME: /tmp

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4
      # ... other steps
      - run: tuist generate
      # ... do something with the project
      - name: Export Tuist session data
        if: failure()
        uses: actions/upload-artifact@v4
        with:
          name: tuist-sessions
          path: /tmp/tuist/sessions/
```

### Xcode 缓存调试 {#cache-daemon-debugging}

要调试 Xcode 缓存问题，请将 `TUIST_CAS_LOG` 设置为文件路径，无论是在运行 `tuist setup cache` 还是在进行构建时。Tuist 会将缓存统计信息和错误追加到该文件中：

```bash
export TUIST_CAS_LOG=$HOME/.local/state/tuist/cas.log
tuist setup cache
xcodebuild build -scheme YourScheme
```

在 CI 上，Tuist 会将此日志写入 `~/.local/state/tuist/cas.log` 无需任何配置。

Xcode 缓存使用后量子密钥交换 (X25519MLKEM768) 连接到 Tuist 缓存，这使得第一条 TLS 消息约为 1.5 KB。如果网络中的防火墙或代理丢弃了该消息导致缓存无法连接，请将其关闭并运行 `tuist setup cache` 再次：

```bash
export TUIST_CAS_CLASSICAL_KEY_EXCHANGE=1
tuist setup cache
```

取消设置该变量并运行 `tuist setup cache` 以重新开启。

## 调整网络超时和重试 {#tuning-network-timeouts}

Tuist 的所有 [Hypertext Transfer Protocol (HTTP)](https://developer.mozilla.org/en-US/docs/Web/HTTP) 流量（包括服务器调用、Registry、Previews 和缓存产物传输）都通过共享的 `URLSession` 进行传输，并具有合理的默认值。在缓慢或拥塞的网络路径上（例如，自托管设置通过企业代理访问对象存储），单个请求可能会因资源不足而在完成前触发资源超时。特别是对于缓存下载，触发超时会使 Tuist 回退到从源代码构建模块，这比等待缓存二进制文件完成要昂贵得多。你可以通过环境变量调整底层设置，当未设置或设置为无效值时将应用默认值：

```bash
# Maximum time (in seconds) a single resource transfer can take before it's cancelled
# (default: 90, or 600 for whole-file transfers such as test-product shard artifacts)
export TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE=600

# Maximum time (in seconds) to wait for new data on an existing request (default: 120)
export TUIST_HTTP_TIMEOUT_INTERVAL_FOR_REQUEST=300

# Maximum number of simultaneous connections per host (default: 20)
export TUIST_HTTP_MAXIMUM_CONNECTIONS_PER_HOST=40

# Maximum retries after the initial attempt (default: 3, maximum: 10)
export TUIST_HTTP_MAXIMUM_RETRY_COUNT=1

# Initial exponential backoff delay in milliseconds (default: 100, maximum: 30000)
export TUIST_HTTP_RETRY_BASE_DELAY_IN_MILLISECONDS=250
```

资源超时是对整个传输过程的绝对时间上限，而非停滞保护，因此它必须足够大以容纳你传输的最大产物。整文件传输（例如分片下载的测试产物）因此默认为 10 分钟而不是 90 秒，并且停滞的传输在 `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_REQUEST` 没有新数据后仍会失败。这些传输会读取 `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE` 仅用于提高其上限，绝不会将其降低到 10 分钟以下，因此选择用于使缓存请求快速失败的值不会同时取消分片对其测试产物的下载。提高 `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE` 可以让可恢复但缓慢的下载完成，而不是超时。对于缓存下载，这意味着实现缓存命中，而不是回退到从源代码构建，因此请有意识地提高它：保持缓慢缓存下载存活的相同值也会延迟回退到从源代码构建。降低 `TUIST_HTTP_MAXIMUM_RETRY_COUNT` 可以防止较长的超时时间在多次尝试中将最坏情况下的等待时间成倍增加。重试延迟在每次失败后翻倍，包含最多一个基础延迟的随机抖动，且永远不会超过 30 秒。

## 信任自定义 CA 证书 {#trusting-a-custom-ca-certificate}

默认情况下，Tuist 会根据操作系统的根证书存储验证 TLS 证书。当你运行使用私有证书颁发机构的自托管 Tuist 或 Kura 服务器时，Tuist 也需要信任该 CA。将根证书安装在系统钥匙串中（并将其标记为受 SSL 信任）是标准方法，但这在无头 CI 主机上通常不可行，因为这些主机没有 GUI 会话或移动设备管理 (MDM) 来设置信任位。

在这些情况下，你可以直接让 Tuist 指向 CA 证书包。该包可以是 PEM 格式（一个或多个拼接的 `-----BEGIN CERTIFICATE-----` 块）或单个 DER 文件。系统根存储与其一起保持受信任状态，因此公共证书继续正常验证，且永远不会绕过证书评估。

```bash
# Path to a PEM/DER CA bundle to trust on top of the system root store (default: unset)
export TUIST_CA_CERTIFICATE=/etc/ssl/certs/self-hosted-ca.pem
```

你还可以在 <.localized_link href="/references/tuist-toml">配置文件</.localized_link>:

```toml
[network]
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"
```

该 `TUIST_CA_CERTIFICATE` 环境变量优先于配置文件，这使得将其作为 CI 密钥提供变得很方便，而无需更改已提交的清单。
