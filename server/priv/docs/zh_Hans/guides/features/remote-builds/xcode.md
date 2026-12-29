---
{
  "title": "Xcode",
  "titleTemplate": ":title · 远程构建 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 的 macOS 运行器上，从 Linux 或 Mac 使用 tuist xcodebuild --remote 构建和测试 Apple 项目，并将应用作为 Preview 返回以在云端模拟器上运行。"
}
---
# Xcode 远程构建 {#xcode-remote-builds}

`tuist xcodebuild build --remote` 会在你账户的某个 Tuist macOS 运行器上构建 Xcode scheme，而 `tuist xcodebuild test --remote` 则在那里运行测试。它会原样发送你的工作副本，包括未提交的更改，因此无需提前推送任何内容。该命令会将构建日志流式传输到你的终端。当 scheme 构建出应用时，它会将应用作为私有 Preview 共享，你可以将其安装到云端模拟器上。

远程构建无需 Mac，因此你可以从以下环境运行：

- **Linux 机器和云端代理。** Linux 容器中的代理可以修改代码、构建 iOS 应用并在模拟器上试运行，而无需拥有 Mac。
- **Mac。** 当你的本地机器缺少相应的 Xcode 版本或算力时，可在运行器上构建，或者让本地机器保持空闲以处理其他工作。

## 前提条件 {#requirements}

- <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>，且账户中至少配置了一个 macOS 运行器配置。
- 一个已连接到其 GitHub 仓库的 Tuist 项目。其完整标识从 `tuist.toml` 中的 `project` 或 `Tuist.swift` 中的 `fullHandle` 读取。.
- 在 Linux 或 macOS 上该仓库的 Git 工作副本。
- 账户管理员，或具有 `account:remote_builds:write` 或 `account:runners:write` 权限且能访问该项目的账户 token。已连接的 Amp 工作区和 Claude Code 环境中的<.localized_link href="/guides/features/remote-builds#agents">代理</.localized_link>自带此 token。账户的每位成员都可以读取远程构建的任务和日志。

## 快速开始 {#quick-start}

在仓库根目录下，构建应用的 scheme：

```bash
tuist xcodebuild build -scheme App --remote
```

`--remote` 在 Linux 上是默认选项，在 Mac 上则是必需的，因为在 Mac 上不带此参数的 `tuist xcodebuild` 会在本地构建。当仓库包含多个项目时，请传递 `-workspace` 或 `-project` 及相对于命令执行目录的路径：

```bash
tuist xcodebuild build -workspace ios/App.xcworkspace -scheme App --remote
```

该命令会上传 commit 和你的更改，将任务加入队列，在运行时打印任务日志，并在结束时提供 Preview 和任务的链接：

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076
Running build App on Tuist Runners
Checking out https://github.com/acme/app.git at 06daaaa0c591c2f3454062608f24bbc1eec0c8dc
Applied the local changes (1 files)
...
Build Succeeded
Sharing App.app as a Preview

Preview    https://tuist.dev/acme/app/previews/01a27421-2de2-7a32-8ea2-fad6d475bd37
Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076

Next: tuist simulator install <simulator> --preview 01a27421-2de2-7a32-8ea2-fad6d475bd37
```

使用 `tuist simulator install <simulator> --preview <id>` 将 Preview 安装到云端模拟器上。如果任务失败，该命令将以非零状态退出，并且编译器错误会指向本地工作副本中的文件。

以相同方式运行测试：

```bash
tuist xcodebuild test -scheme AppTests --remote
tuist xcodebuild test -scheme AppTests --remote -only-testing AppTests/LoginTests
```

如果不指定 `-destination`，测试将在运行器 Xcode 中第一个可用的 iPhone 模拟器上运行。结果会显示在<.localized_link href="/guides/features/test-insights">测试洞察</.localized_link>中，并且命令会打印测试运行的链接。

## 运行器上的执行流程 {#what-runs}

每次远程构建都会在全新的 macOS 运行器上作为一个任务运行：

1. **代码检出。** 任务会检出你当前工作副本所在的 commit，路径与 CI 检出仓库的路径相同，并应用你未提交的更改（包括未跟踪的文件）。运行器永远不会克隆仓库：CLI 会直接上传 commit 本身，因此构建适用于私有仓库以及仅存在于你本地机器上的 commit。
2. **缓存。** 任务会挂载仓库的 Xcode 编译缓存和 Tuist 模块缓存，以及 [你列出的缓存卷](#ci-caches)。它会读取这些缓存但不会保存，因为你的更改尚未经过审查。
3. **环境准备。** 它会运行你的 [准备脚本](#prepare)，然后如果工作区或项目目录中包含 `Tuist.swift`，则运行 `tuist install` 和 `tuist generate`, `Project.swift` 或 `Workspace.swift`. `tuist` 使用仓库通过 mise 固定的版本，如果未固定则使用运行器自带的版本。
4. **构建。** 它会使用你的 scheme 运行 `tuist xcodebuild`，配置默认为 `Debug`（除非你传递了 `-configuration`），构建目标为通用的 iOS 模拟器。
5. **Preview。** 当构建生成 iOS 模拟器应用时，它会将其作为预览分享。该预览是私有的，不会发送任何通知。

任务最长可运行 60 分钟。上传的源码会在构建完成后约一天被删除。

## 跟踪、分离和取消 {#jobs}

在命令跟踪任务期间，按 Ctrl-C 可取消任务。若要将任务加入队列并立即返回，请传入 `--detach`:

```bash
tuist xcodebuild build -scheme App --remote --detach
```

```text
✔ Sent 06daaaa0c5 (9.8 MB) and 1 changed files (153 bytes)
✔ Queued job 4000000000000076

Dashboard  https://tuist.dev/acme/runners/runs/4000000000000076/jobs/4000000000000076
Terminal   tuist runner job logs 4000000000000076 --follow
```

然后，你可以使用 <.localized_link href="/guides/features/remote-builds#jobs">`tuist runner job` 命令</.localized_link>从任何设备跟踪或停止它.

## 在 Agent 中使用远程构建 {#agents}

向编码 Agent 提供类似以下的提示，以构建你的应用并在模拟器中展示：

```text
Build the iOS app with `tuist xcodebuild build -scheme App --remote`
from the repository root. It prints a Preview ID when the build succeeds.
Create a simulator with `tuist simulator create --preview <id>`, launch
the app with `tuist simulator launch`, and take a screenshot with
`tuist simulator screenshot`. If the build fails, fix the error it
points to and build again. You're done when you've shown me a
screenshot of the app and deleted the simulator.
```

## 配置 {#configuration}

远程构建无需配置即可运行。仓库根目录的 `tuist.toml` 可用于选择 Xcode 版本、准备 Runner 并附加 CI 缓存。CLI 会在构建时发送该文件，因此对它的更改会在提交前生效。

```toml
project = "acme/app"

[sandbox.macos]
xcode = "26.3"
boot = "scripts/prepare-mac"

[remote.macos]
prepare = "scripts/prepare-remote-build"

[[remote.macos.caches]]
key = "spm"
paths = ["~/Library/Caches/org.swift.swiftpm", ".build"]
size = "20gb"
```

| 键 | 描述 |
| --- | --- |
| `[sandbox.macos] xcode` | Xcode 版本，例如 `"26.3"` |
| `[sandbox.macos] os` | macOS 版本，例如 `"macos-26"` |
| `[remote.macos] prepare` | 一个用于 [准备 Runner](#prepare) |
| `[[remote.macos.caches]]` | [CI 缓存](#ci-caches) 附加 |

构建将在账户的第一个 macOS Runner 配置上运行（按名称），使用固定的 Xcode 和 macOS 版本；如果文件中均未固定，则在其第一个配置上运行。`prepare` 默认为 `[sandbox.macos] boot`，这也会准备<.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>.

### 准备 Runner {#prepare}

准备脚本会安装构建所需的除 Xcode 和 Tuist 之外的工具，例如仓库的 mise 工具、Ruby gems、CocoaPods 或代码生成器。它在缓存附加后运行，此时 mise 的 shims 已在 `PATH` 中，因此 `mise install` 安装的工具也会在后续步骤中运行：

```bash
#!/bin/bash
set -euo pipefail
mise install
bundle install
bundle exec pod install
```

提供相对于仓库根目录的路径，并使其可执行（`chmod +x`）。脚本执行失败会导致构建失败。

### 复用 CI 缓存 {#ci-caches}

Xcode 编译缓存和 Tuist 模块缓存始终会被附加。要复用在 Tuist Runner 上保留的其他 CI 缓存，请列出 CI 的<.localized_link href="/guides/features/runners/cache-volumes">缓存卷</.localized_link>步骤使用的相同键，以及它们各自包含的路径：最多 16 个缓存，每个最多 8 个路径。路径相对于仓库根目录或以 `~/` 开头。键不能以 `tuist-` 开头，这是 Tuist 自身缓存使用的。`size` 接受诸如 `"20gb"` 或 `"500mb"` 的值.

当你的 CI 使用 <.localized_link href="/guides/features/projects/best-practices">`tuist/install`</.localized_link> 安装依赖时，请列出它使用的键，并将包的 `.build` 目录作为路径，远程构建将像 CI 一样从中安装包。键为 `install-v1-<job>`，如果包目录不是仓库根目录，则后跟包目录，除非步骤设置了 `cache-key`:

```toml
[[remote.macos.caches]]
key = "install-v1-build"
paths = [".build"]
```

远程构建只读取缓存卷而从不保存它，因此只有 CI 对仓库分支和拉取请求的构建才会预热它。缓存问题永远不会导致构建失败：任务会记录警告并在没有缓存的情况下构建。

> [!NOTE]
> macOS 27 上的 Runner 尚未附加缓存卷，因此那里的构建将在没有缓存的情况下启动。请使用 `[sandbox.macos]` 固定一个在 macOS 26 上运行的 Xcode 以使用它们。

### 构建密钥 {#secrets}

私有 Swift 包和 CocoaPods 仓库需要凭据。请将它们存储为账户的<.localized_link href="/guides/features/remote-builds#secrets">密钥</.localized_link>，以便项目的远程构建使用。构建时会将其作为环境变量传入，准备脚本可读取这些变量，例如让 Git 能够访问私有包：

```bash
git config --global url."https://x-access-token:${GITHUB_TOKEN}@github.com/".insteadOf "https://github.com/"
```

## 命令参考 {#reference}

```bash
tuist xcodebuild build|test -scheme <scheme> [xcodebuild options] \
  [--remote] [--detach] [--no-preview] [--path <directory>]
```

| 选项 | 描述 |
| --- | --- |
| `-scheme` | 要构建或测试的 scheme。必填。 |
| `-workspace`, `-project` | 相对于当前目录的 workspace 或 project。 |
| `-configuration` | 构建配置。默认为 `Debug`. |
| `-destination` | 目标设备。默认为 iOS 模拟器。 |
| `-only-testing` | 要运行的测试，可重复。仅限测试。 |
| `--remote` | 在 Tuist 的 Runner 上构建。Linux 上的默认选项。 |
| `--detach` | 将任务加入队列并返回，不进行跟踪。 |
| `--no-preview` | 不将应用作为 Preview 分享。 |
| `--path` | 包含 `tuist.toml` 的目录。默认为当前目录。 |

构建默认为 `generic/platform=iOS Simulator`，测试默认为第一个可用的 iPhone 模拟器。目前不支持其他 `xcodebuild` 选项，命令会停止并报错指出这些选项。
