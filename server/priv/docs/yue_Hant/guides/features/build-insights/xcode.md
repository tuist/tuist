---
{
  "title": "Xcode 建置分析",
  "titleTemplate": ":title · 建置分析 · 功能 · 指南 · Tuist",
  "description": "喺 Tuist 儀表板追蹤 Xcode 建置分析，監控本機同 CI 建置效能。"
}
---
# Xcode 建置分析 {#xcode-build-insights}

處理大型專案唔應該要重複建置相同嘅程式碼。Tuist 建置分析等你追蹤建置數據，咁你就可以喺本機同 CI 建置時間成為瓶頸前發現趨勢。

建置分析由 `tuist inspect build` 指令驅動，通常會加入至你 scheme 嘅 post-action。

要開始追蹤本機建置時間，你可以利用 `tuist inspect build` 指令，將佢加入到你 scheme 嘅 post-action：

![用於檢查建置嘅 Post-action](/images/guides/features/build-insights/inspect-build-scheme-post-action.png)

> [!NOTE]
> 將「Provide build settings from」欄位設定為可執行檔或你嘅主要建置目標，以擷取建置設定。

> [!NOTE]
> 當建置失敗時，post-scheme action 唔會被執行。
>
> 喺嗰種情況下，你可以透過將 `runPostActionsOnFailure` 設定為 `YES` 嚟執行佢。喺 `<BuildAction>` 元素喺 scheme 嘅 `.xcscheme` 檔案：
>
> ```diff
> <BuildAction
>    buildImplicitDependencies="YES"
>    parallelizeBuildables="YES"
> +  runPostActionsOnFailure="YES">
> ```

對於 [Mise](https://mise.jdx.dev/)，請啟用 `tuist` 喺 post-action 環境中：

```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
```

> [!TIP]
> **Mise 路徑解析**
>
> 你環境嘅 `PATH` 唔會被 scheme post action 繼承，所以請使用 Mise 嘅絕對路徑。呢個取決於你安裝 Mise 嘅方式。建置設定應該從目標繼承，咁 `mise` 就可以從 `$SRCROOT`.

對於 [Homebrew](https://brew.sh/)，請將 Homebrew 路徑加入 post-action 環境：

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
tuist inspect build
```

登入後，本機建置就會被追蹤並可喺 Tuist 儀表板查看：

> [!TIP]
> 要快速存取儀表板，請執行 `tuist project show --web` 透過 CLI。

![具有建置分析嘅儀表板](/images/guides/features/build-insights/builds-dashboard.png)

<!-- @snippet: ./_xcode-ci -->

<!-- @snippet: ./_xcode-network-trusted -->

<!-- @snippet: ./_xcode-machine-metrics -->

<!-- @snippet: ./_xcode-actor-claim -->

<!-- @snippet: ./_xcode-custom-metadata -->
