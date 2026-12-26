---
{
  "title": "Xcode 預覽",
  "titleTemplate": ":title · 預覽 · Tuist",
  "description": "分享來自現有 Xcode 專案和 Tuist 生成專案的應用程式預覽。"
}
---
# Xcode 預覽

建置你的應用程式，然後使用 `tuist share` 將其發布至你的 Tuist 專案。請先透過<.localized_link href="/guides/get-started/existing-xcode-project">現有 Xcode 專案</.localized_link>或<.localized_link href="/guides/get-started/generated-xcode-project">生成的專案</.localized_link>指南連結你的專案。

## 建置並分享

針對 Tuist 生成的專案：

```bash
tuist generate App
tuist xcodebuild build -scheme App -workspace App.xcworkspace \
  -configuration Debug -sdk iphonesimulator
tuist share App
```

針對現有 Xcode 專案：

```bash
tuist xcodebuild build -scheme App -project App.xcodeproj \
  -configuration Debug -sdk iphonesimulator
tuist share App --configuration Debug --platforms iOS
```

將 scheme、project 和 workspace 名稱替換為你自己的。若要分享 Release 建置，在建置時使用 `-configuration Release`，在分享時使用 `--configuration Release`。

## 實體裝置

你必須負責使用允許在接收者裝置上安裝的 provisioning profile 來簽署實體裝置建置。請以實體裝置為目標進行建置，而非使用 simulator SDK：

```bash
tuist xcodebuild build -scheme App -project App.xcodeproj \
  -configuration Debug -destination 'generic/platform=iOS'
tuist share App --configuration Debug --platforms iOS
```

你也可以分享已匯出的 IPA：

```bash
tuist share App.ipa
```

接收者可以在其行動裝置上開啟 IPA 預覽連結來安裝應用程式。驗證與專案的預覽可見性設定仍然適用。

## CI 與建置編號

使用你現有的<.localized_link href="/guides/integrations/continuous-integration">CI 驗證</.localized_link>，並確保每次新建置的 `CFBundleVersion` 都是唯一的。例如，使用 GitHub Actions 的 <code v-pre>${{ github.run_number }}</code>。再次透過 `tuist share` 上傳相同的二進位檔和建置編號將會失敗，而不會建立重複項目。

```bash
tuist share App --track beta --release-notes "Fix sign-in"
```

請參閱 <.localized_link href="/guides/features/previews#run-a-preview">執行預覽</.localized_link> 以了解如何執行已發布的建置、存取權限、發布軌跡以及 README 徽章。

<!-- @snippet: ./_tuist-share -->

接收者可以使用 <.localized_link href="/guides/features/previews/run/macos">Tuist macOS 應用程式</.localized_link> 或 <.localized_link href="/guides/features/previews/run/ios">iPhone 應用程式</.localized_link> ，無需依賴建置系統整合。iPhone 指南也涵蓋了 <.localized_link href="/guides/features/previews/run/ios#in-app-update-notifications">應用程式內更新通知</.localized_link> ，搭配 Tuist SDK 使用。
