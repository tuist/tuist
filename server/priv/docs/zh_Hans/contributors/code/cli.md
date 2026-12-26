---
{
  "title": "CLI",
  "titleTemplate": ":title · 代码 · 贡献者 · Tuist",
  "description": "为 Tuist CLI 做贡献。"
}
---
# CLI {#cli}

来源： [github.com/tuist/tuist/tree/main/Tuist](https://github.com/tuist/tuist/tree/main/Tuist) 并 [github.com/tuist/tuist/tree/main/cli](https://github.com/tuist/tuist/tree/main/cli)

## 用途 {#what-it-is-for}

CLI 是 Tuist 的核心。它负责项目生成、自动化工作流（test、run、graph 和 inspect），并提供与 Tuist 服务端的接口，支持身份验证、缓存、洞察、预览、Registry 和选择性测试等功能。

## 如何贡献 {#how-to-contribute}

### 要求 {#requirements}

- macOS 14.0+
- Xcode 26+

### 本地设置 {#set-up-locally}

- 克隆仓库： `git clone git@github.com:tuist/tuist.git`
- 通过 [官方安装脚本](https://mise.jdx.dev/getting-started.html) （非 Homebrew）并运行 `mise install`
- 安装 Tuist 依赖： `tuist install`
- 生成工作区： `tuist generate`

生成的项目会自动打开。如果稍后需要重新打开，请运行 `open Tuist.xcworkspace`.

> [!NOTE]
> **`xed .`**
>
> 如果尝试使用 `xed .`打开项目，它将打开包而非 Tuist 生成的工作区。请使用 `Tuist.xcworkspace`.


### !WARNING {#run-tuist}

#### ProjectDescription 编译 {#from-xcode}

编辑 `tuist` scheme 并设置参数，例如 `generate --no-open`。将工作目录设置为项目根目录（或使用 `--path`).

> [通过 Xcode]
> **ProjectDescription 编译**
>
> CLI 依赖于 `ProjectDescription` 的构建。如果运行失败，请 `Tuist-Workspace` 先构建 scheme。


#### ProjectDescription 编译 {#from-the-terminal}

CLI 依赖于 

```bash
tuist generate --no-open
```

然后构建 `tuist` 可执行文件，并从 DerivedData 运行：

```bash
tuist_build_dir="$(xcodebuild -workspace Tuist.xcworkspace -scheme tuist -configuration Debug -destination 'platform=macOS' -showBuildSettings | awk -F' = ' '/BUILT_PRODUCTS_DIR/{print $2; exit}')"

"$tuist_build_dir/tuist" generate --path /path/to/project --no-open
```

通过终端', '首先生成工作区：', '然后构建 ', ' 可执行文件，并从 DerivedData 运行：', '或者通过 Swift Package Manager：']

```bash
swift build --product ProjectDescription
swift run tuist generate --path /path/to/project --no-open
```
