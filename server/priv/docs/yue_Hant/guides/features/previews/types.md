---
{
  "title": "支援嘅預覽類型",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "流動應用程式、macOS 應用程式同命令列預覽嘅封裝同相容性要求。"
}
---
# 支援嘅預覽類型

預覽類型決定咗你要封裝啲乜同埋佢可以喺邊度運行，同產生佢嘅建構系統無關。每個發佈工作流程都有自己嘅簽名同資格要求。

## 流動應用程式 {#mobile-apps}

- **Android：** 已簽名嘅應用程式 APK。接收者需要相容嘅 Android 裝置或模擬器。Android App Bundles (`.aab`) 唔係預覽安裝套件。
- **Apple：** 模擬器用嘅 application bundle，或者實體裝置匯出嘅 IPA。裝置建構需要 provisioning profile 嚟允許安裝喺接收者嘅裝置上。

The <.localized_link href="/guides/features/previews/xcode">Xcode</.localized_link>, <.localized_link href="/guides/features/previews/gradle">Gradle</.localized_link>、 <.localized_link href="/guides/features/previews/bazel">Bazel</.localized_link> 指南描述咗每個工作流程可以發佈邊啲輸出。例如，Bazel 同 Struo 發佈支援符合資格嘅 Apple 模擬器同 macOS 應用程式，唔支援實體裝置建構。

## 桌面應用程式 {#desktop-apps}

分享已建構嘅 macOS application bundle：

```bash
tuist share path/to/MyApp.app
```

簽名同公證要求仍然適用。桌面 application bundle 同 Tuist macOS 應用程式唔同，後者係接收者用嚟運行預覽嘅應用程式。

## 命令列工具 {#command-line-tools}

分享 macOS 或 Linux 上嘅獨立可執行檔：

```bash
tuist share path/to/my-tool
```

如果 CLI 需要資源 bundle、動態函式庫或輔助可執行檔，請組裝一個發佈目錄並相對於該目錄指定其進入點：

```bash
tuist share path/to/distribution --executable bin/my-tool
```

成個發佈目錄都會被上傳。請包含你嘅工具需要嘅函式庫、資源同輔助程式，並確保佢可以喺你嘅建構目錄之外運行。腳本需要 shebang 同安裝喺接收者系統上嘅直譯器。

可執行檔本身冇圖示。使用 `--icon` 傳遞 PNG 以喺預覽中顯示，例如 Linux 桌面應用程式：

```bash
tuist share path/to/distribution --executable bin/my-app --icon path/to/icon.png
```

## 多個 CLI 目標 {#multiple-cli-targets}

一個預覽會將同一個 commit 嘅同一個 CLI 建構分組；每個建構包含一個作業系統同一個或多個 CPU 架構嘅發佈。例如，一個預覽可以包含 macOS arm64、macOS x86_64 同 Linux x86_64 發佈。通用 macOS 可執行檔可以喺一個建構中涵蓋兩種 Mac 架構。

分別建構每個目標，然後從同一個 Git checkout 依序發佈，使用相同嘅進入點 basename 同 track：

```bash
tuist share dist/macos-arm64 --executable bin/tuist --track pr
tuist share dist/macos-x86_64 --executable bin/tuist --track pr
tuist share dist/linux-x86_64 --executable bin/tuist --track pr
```

呢啲上傳會將建構加入到同一個預覽連結。請喺所有上傳中保持 project、commit、發佈帳戶、CLI 名稱同 track 一致。Tuist 會選擇符合接收者作業系統同 CPU 架構嘅建構。

## 客戶端同伺服器相容性 {#client-and-server-compatibility}

使用最新嘅 Tuist CLI 嚟運行桌面同命令列預覽。如果你自行託管 Tuist，請喺發佈呢啲類型之前更新你嘅伺服器。流動預覽繼續支援較舊嘅客戶端。

為接收者嘅作業系統同 CPU 架構進行建構。Tuist 唔會交叉編譯你嘅應用程式或安裝其相依性；Linux 工具亦需要相容嘅系統函式庫。

預覽會以你嘅使用者帳戶權限運行，而唔係喺沙盒中。請只運行你信任嘅作者同 pull request 嘅建構。

請參閱 <.localized_link href="/guides/features/previews/run/cli">使用 CLI 運行預覽</.localized_link> 以了解執行行為同參數轉發，以及 <.localized_link href="/guides/features/previews#visibility">預覽概覽</.localized_link> 以了解存取權、track 同 README 徽章。
