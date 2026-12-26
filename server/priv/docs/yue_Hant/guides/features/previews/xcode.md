---
{
  "title": "Xcode 預覽",
  "titleTemplate": ":title · 預覽 · Tuist",
  "description": "分享現有 Xcode 專案同 Tuist 生成專案嘅應用程式預覽。"
}
---
# Xcode 預覽

建置你嘅應用程式，然後使用 `tuist share` 將佢發佈到你嘅 Tuist 專案。請先使用<.localized_link href="/guides/get-started/existing-xcode-project">現有 Xcode 專案</.localized_link>或<.localized_link href="/guides/get-started/generated-xcode-project">生成專案</.localized_link>指南連接你嘅專案。

## 建置同分享

對於 Tuist 生成嘅專案：

```bash
tuist generate App
tuist xcodebuild build -scheme App -workspace App.xcworkspace \
  -configuration Debug -sdk iphonesimulator
tuist share App
```

對於現有 Xcode 專案：

```bash
tuist xcodebuild build -scheme App -project App.xcodeproj \
  -configuration Debug -sdk iphonesimulator
tuist share App --configuration Debug --platforms iOS
```

將 scheme、project 同 workspace 名稱替換成你自己嘅。要分享 Release 建置，請在建置時使用 `-configuration Release`，分享時使用 `--configuration Release`。

## 實體裝置

你有責任使用允許喺接收者裝置上安裝嘅 provisioning profile 嚟簽署裝置建置。請使用裝置目的地而非模擬器 SDK 嚟建置：

```bash
tuist xcodebuild build -scheme App -project App.xcodeproj \
  -configuration Debug -destination 'generic/platform=iOS'
tuist share App --configuration Debug --platforms iOS
```

你亦可以分享已經匯出嘅 IPA：

```bash
tuist share App.ipa
```

接收者可以喺流動裝置上開啟 IPA 預覽連結嚟安裝應用程式。身份驗證同專案嘅預覽可見性設定仍然適用。

## CI 同建置編號

使用你現有嘅<.localized_link href="/guides/integrations/continuous-integration">CI 驗證</.localized_link>，並確保每次新建置嘅 `CFBundleVersion` 都係唯一。例如，使用 GitHub Actions 嘅 <code v-pre>${{ github.run_number }}</code>。透過 `tuist share` 再次上傳相同嘅二進制檔同建置編號會失敗，而唔係建立重複項目。

```bash
tuist share App --track beta --release-notes "Fix sign-in"
```

請參閱 <.localized_link href="/guides/features/previews#run-a-preview">執行預覽</.localized_link> 以了解如何執行已發佈嘅建置、存取權限、追蹤同 README 徽章。

<!-- @snippet: ./_tuist-share -->

接收者可以使用 <.localized_link href="/guides/features/previews/run/macos">Tuist macOS 應用程式</.localized_link> 或 <.localized_link href="/guides/features/previews/run/ios">iPhone 應用程式</.localized_link> ，獨立於建置系統整合之外。iPhone 指南亦涵蓋 <.localized_link href="/guides/features/previews/run/ios#in-app-update-notifications">使用 Tuist SDK 嘅應用程式內更新通知</.localized_link> 。
