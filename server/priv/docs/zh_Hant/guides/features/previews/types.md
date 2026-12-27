---
{
  "title": "支援的預覽類型",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "行動應用程式、macOS 應用程式和命令列預覽的封裝與相容性需求。"
}
---
# 支援的預覽類型

預覽類型決定了你要封裝的內容以及它可以執行的環境，這與產生它的建置系統無關。每個發布工作流程都有其各自的簽章與資格需求。

## 行動應用程式 {#mobile-apps}

- **Android：** 已簽章的應用程式 APK。接收者需要相容的 Android 裝置或模擬器。Android App Bundles (`.aab`) 不是預覽安裝套件。
- **Apple：** 模擬器的應用程式套件，或匯出用於實體裝置的 IPA。裝置建置需要佈建設定檔，以允許在接收者的裝置上安裝。

該 <.localized_link href="/guides/features/previews/xcode">Xcode</.localized_link>, <.localized_link href="/guides/features/previews/gradle">Gradle</.localized_link>、 <.localized_link href="/guides/features/previews/bazel">Bazel</.localized_link> 指南說明每個工作流程可以發布哪些輸出。例如，Bazel 和 Struo 發布支援符合條件的 Apple 模擬器和 macOS 應用程式，而非實體裝置建置。

## 桌面應用程式 {#desktop-apps}

分享已建置的 macOS 應用程式套件：

```bash
tuist share path/to/MyApp.app
```

簽章與公正要求仍然適用。桌面應用程式套件與 Tuist macOS 應用程式不同，後者可供接收者用來執行預覽。

## 命令列工具 {#command-line-tools}

分享 macOS 或 Linux 上的獨立可執行檔：

```bash
tuist share path/to/my-tool
```

如果 CLI 需要資源套件、動態連結庫或輔助可執行檔，請組建一個發布目錄，並指定相對於該目錄的進入點：

```bash
tuist share path/to/distribution --executable bin/my-tool
```

整個發布目錄都會被上傳。請包含你的工具所需的連結庫、資源和輔助程式，並確保它可以在建置目錄之外執行。指令碼需要 shebang 以及接收者系統上已安裝的直譯器。

可執行檔本身不帶有圖示。透過 `--icon` 傳入 PNG 以在預覽中顯示圖示，例如用於 Linux 桌面應用程式：

```bash
tuist share path/to/distribution --executable bin/my-app --icon path/to/icon.png
```

## 多個 CLI 目標 {#multiple-cli-targets}

預覽會將同一個 CLI 在單一 commit 的建置分組；每個建置包含一個作業系統及一個或多個 CPU 架構的發布內容。例如，一個預覽可以包含 macOS arm64、macOS x86_64 和 Linux x86_64 發布內容。通用 macOS 可執行檔可在單一建置中涵蓋兩種 Mac 架構。

分別建置每個目標，然後從同一個 Git checkout 依序發布發布內容，使用相同的進入點基本名稱和 track：

```bash
tuist share dist/macos-arm64 --executable bin/tuist --track pr
tuist share dist/macos-x86_64 --executable bin/tuist --track pr
tuist share dist/linux-x86_64 --executable bin/tuist --track pr
```

這些上傳會將建置新增至相同的預覽連結。請在所有上傳中保持專案、commit、發布帳號、CLI 名稱和 track 一致。Tuist 會選擇符合接收者作業系統和 CPU 架構的建置。

## 客戶端與伺服器相容性 {#client-and-server-compatibility}

使用最新的 Tuist CLI 來執行桌面和命令列預覽。如果你自行託管 Tuist，請在發布這些類型之前更新伺服器。行動預覽繼續支援較舊的客戶端。

針對接收者的作業系統和 CPU 架構進行建置。Tuist 不會交叉編譯你的應用程式或安裝其相依性；Linux 工具也需要相容的系統連結庫。

預覽會以你的使用者帳戶權限執行，而不是在沙箱中執行。請僅執行你信任的作者和拉取請求的建置。

請參閱 <.localized_link href="/guides/features/previews/run/cli">使用 CLI 執行預覽</.localized_link> 以了解執行行為與引數轉發，以及 <.localized_link href="/guides/features/previews#visibility">預覽概觀</.localized_link> 以了解存取權限、tracks 與 README 徽章。
