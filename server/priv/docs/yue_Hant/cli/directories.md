---
{
  "title": "目錄",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "了解 Tuist 點樣整理佢嘅設定、快取同狀態目錄。"
}
---
# 目錄 {#directories}

Tuist 會將檔案整理喺你系統嘅多個目錄入面，遵循 [XDG Base Directory Specification](https://specifications.freedesktop.org/basedir-spec/basedir-spec-latest.html) 嘅標準，提供一個清晰、標準嘅方法嚟管理設定、快取同狀態檔案。

## 支援嘅環境變數 {#supported-environment-variables}

Tuist 支援標準 XDG 變數同埋 Tuist 專屬嘅前綴變體。Tuist 專屬變體（以 `TUIST_` 為前綴）會優先使用，等你可以獨立設定 Tuist，唔受其他應用程式影響。

### 設定目錄 {#configuration-directory}

**環境變數：**
- `TUIST_XDG_CONFIG_HOME` （優先採用）
- `XDG_CONFIG_HOME`

**預設：** `~/.config/tuist`

**用途：**
- 伺服器憑證（`credentials/{host}.json`)

**例子：**
```bash
# Set Tuist-specific config directory
export TUIST_XDG_CONFIG_HOME=/custom/config
tuist auth login

# Or use standard XDG variable
export XDG_CONFIG_HOME=/custom/config
tuist auth login
```

### 快取目錄 {#cache-directory}

**環境變數：**
- `TUIST_XDG_CACHE_HOME` （優先採用）
- `XDG_CACHE_HOME`

**預設：** `~/.cache/tuist`

**用途：**
- **外掛程式**: 已下載並編譯的插件快取
- **ProjectDescriptionHelpers**: 已編譯的專案描述輔助工具
- **清單檔**: 已快取的資訊清單檔案
- **專案**: 已產生的自動化專案快取
- **EditProjects**: edit 指令的快取
- **執行**: 測試與建置執行的分析數據
- **二進位檔**: 建置產物二進位檔 (無法跨環境共用)
- **選擇性測試**: 選擇性測試快取

**例子：**
```bash
# Set Tuist-specific cache directory
export TUIST_XDG_CACHE_HOME=/tmp/tuist-cache
tuist cache

# Or use standard XDG variable
export XDG_CACHE_HOME=/tmp/cache
tuist cache
```

### 狀態目錄 {#state-directory}

**環境變數：**
- `TUIST_XDG_STATE_HOME` （優先採用）
- `XDG_STATE_HOME`

**預設：** `~/.local/state/tuist`

**用途：**
- **工作階段**: 工作階段記錄與網路錄製 (`sessions/{uuid}/`)
- **鎖定**: 驗證鎖定檔案 (`{handle}.sock`)

**例子：**
```bash
# Set Tuist-specific state directory
export TUIST_XDG_STATE_HOME=/var/log/tuist
tuist generate

# Or use standard XDG variable
export XDG_STATE_HOME=/var/log
tuist generate
```

## 優先順序 {#precedence-order}

決定使用邊個目錄時，Tuist 會按以下順序檢查環境變數：

1. **Tuist 專屬變數** （例如， `TUIST_XDG_CONFIG_HOME`)
2. **標準 XDG 變數** （例如， `XDG_CONFIG_HOME`)
3. **預設位置** （例如， `~/.config/tuist`)

咁樣你可以：
- 使用標準 XDG 變數統一整理所有應用程式
- 需要為 Tuist 設定唔同位置時，可用 Tuist 專屬變數覆蓋
- 無需任何設定即可使用合理嘅預設值

## 常見使用案例 {#common-use-cases}

### 按專案隔離 Tuist {#isolating-tuist-per-project}

你可能想按專案隔離 Tuist 嘅快取同狀態：

```bash
# In your project's .envrc (using direnv)
export TUIST_XDG_CACHE_HOME="$PWD/.tuist/cache"
export TUIST_XDG_STATE_HOME="$PWD/.tuist/state"
export TUIST_XDG_CONFIG_HOME="$PWD/.tuist/config"
```

### CI/CD 環境 {#ci-cd-environments}

喺 CI 環境中，你可能想使用臨時目錄：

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

### 使用隔離目錄進行除錯 {#debugging-with-isolated-directories}

除錯時，你可能想要一個乾淨嘅環境：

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
