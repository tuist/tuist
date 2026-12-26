---
{
  "title": "目录",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "了解 Tuist 如何组织其配置、缓存和状态目录。"
}
---
# 目录 {#directories}

Tuist 在系统的多个目录中组织文件，遵循 [XDG Base Directory 规范](https://specifications.freedesktop.org/basedir-spec/basedir-spec-latest.html)，在系统上的多个目录中组织其文件。这提供了一种整洁、标准的方式来管理配置、缓存和状态文件。

## 支持的环境变量 {#supported-environment-variables}

Tuist 支持标准 XDG 变量和 Tuist 特有的前缀变体。Tuist 特有的变体（前缀为 `TUIST_`）具有更高的优先级，允许你将 Tuist 与其他应用程序分开配置。

### 配置目录 {#configuration-directory}

**环境变量：**
- `TUIST_XDG_CONFIG_HOME` （优先）
- `XDG_CONFIG_HOME`

**默认：** `~/.config/tuist`

**用于：**
- 服务器凭据（`credentials/{host}.json`)

**示例：**
```bash
# Set Tuist-specific config directory
export TUIST_XDG_CONFIG_HOME=/custom/config
tuist auth login

# Or use standard XDG variable
export XDG_CONFIG_HOME=/custom/config
tuist auth login
```

### 缓存目录 {#cache-directory}

**环境变量：**
- `TUIST_XDG_CACHE_HOME` （优先）
- `XDG_CACHE_HOME`

**默认：** `~/.cache/tuist`

**用于：**
- **Plugins**: 下载并编译的插件缓存
- **ProjectDescriptionHelpers**: 编译后的项目描述辅助文件
- **Manifests**: 已缓存的清单文件
- **Projects**: 生成的自动化项目缓存
- **EditProjects**: edit 命令缓存
- **Runs**: 测试与构建运行分析数据
- **Binaries**: 构建产物二进制文件（不可跨环境共享）
- **SelectiveTests**: 选择性测试缓存

**示例：**
```bash
# Set Tuist-specific cache directory
export TUIST_XDG_CACHE_HOME=/tmp/tuist-cache
tuist cache

# Or use standard XDG variable
export XDG_CACHE_HOME=/tmp/cache
tuist cache
```

### 状态目录 {#state-directory}

**环境变量：**
- `TUIST_XDG_STATE_HOME` （优先）
- `XDG_STATE_HOME`

**默认：** `~/.local/state/tuist`

**用于：**
- **会话**: 会话日志与网络录制(`sessions/{uuid}/`)
- **锁**: 身份验证锁文件(`{handle}.sock`)

**示例：**
```bash
# Set Tuist-specific state directory
export TUIST_XDG_STATE_HOME=/var/log/tuist
tuist generate

# Or use standard XDG variable
export XDG_STATE_HOME=/var/log
tuist generate
```

## 优先级顺序 {#precedence-order}

在确定使用哪个目录时，Tuist 会按以下顺序检查环境变量：

1. **Tuist 专属变量** （例如， `TUIST_XDG_CONFIG_HOME`)
2. **标准 XDG 变量** （例如， `XDG_CONFIG_HOME`)
3. **默认位置** （例如， `~/.config/tuist`)

这使你能够：
- 使用标准 XDG 变量统一组织所有应用
- 在需要为 Tuist 指定不同位置时，使用 Tuist 专属变量进行覆盖
- 无需任何配置即可采用合理的默认值

## 常见用例 {#common-use-cases}

### 按项目隔离 Tuist {#isolating-tuist-per-project}

你可能希望按项目隔离 Tuist 的缓存和状态：

```bash
# In your project's .envrc (using direnv)
export TUIST_XDG_CACHE_HOME="$PWD/.tuist/cache"
export TUIST_XDG_STATE_HOME="$PWD/.tuist/state"
export TUIST_XDG_CONFIG_HOME="$PWD/.tuist/config"
```

### CI/CD 环境 {#ci-cd-environments}

在 CI 环境中，你可能希望使用临时目录：

```yaml
# GitHub Actions example
env:
  TUIST_XDG_CACHE_HOME: /tmp/tuist-cache
  TUIST_XDG_STATE_HOME: /tmp/tuist-state

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - run: tuist generate
      - name: Upload logs
        if: failure()
        uses: actions/upload-artifact@v4
        with:
          name: tuist-logs
          path: /tmp/tuist-state/logs/*.log
```

### 使用隔离目录进行调试 {#debugging-with-isolated-directories}

在调试问题时，你可能需要一个全新的环境：

```bash
# Create temporary directories for debugging
export TUIST_XDG_CACHE_HOME=$(mktemp -d)
export TUIST_XDG_STATE_HOME=$(mktemp -d)
export TUIST_XDG_CONFIG_HOME=$(mktemp -d)

# Run Tuist commands
tuist generate

# Clean up when done
rm -rf $TUIST_XDG_CACHE_HOME $TUIST_XDG_STATE_HOME $TUIST_XDG_CONFIG_HOME
```
