---
{
  "title": "Xcode 建置洞察",
  "titleTemplate": ":title · 建置洞察 · 功能 · 指南 · Tuist",
  "description": "在 Tuist 儀表板中追蹤 Xcode 建置分析，以監控本機與 CI 建置效能。"
}
---
# Xcode 建置洞察 {#xcode-build-insights}

開發大型專案不應需要反覆重新建置相同的程式碼。Tuist 建置洞察讓你追蹤建置分析資料，以便在本機與 CI 建置時間成為瓶頸前找出趨勢。

建置洞察由 `tuist inspect build` 指令驅動，通常會新增至 scheme 的 post-action。

若要開始追蹤本機建置時間，你可以利用 `tuist inspect build` 指令，將其新增至 scheme 的 post-action 中：

![用於檢查建置的 Post-action](/images/guides/features/build-insights/inspect-build-scheme-post-action.png)

> [!NOTE]
> 將「Provide build settings from」欄位設定為可執行檔或主要建置目標，以擷取建置設定。

> [!NOTE]
> 當建置失敗時，不會執行 scheme 的 post-action。
>
> 在這種情況下，你可以透過將 `runPostActionsOnFailure` 設定為 `YES` 來執行它，設定位置在 `<BuildAction>` 元素，該元素屬於 scheme 的 `.xcscheme` 檔案中：
>
> ```diff
> <BuildAction
>    buildImplicitDependencies="YES"
>    parallelizeBuildables="YES"
> +  runPostActionsOnFailure="YES">
> ```

若使用 [Mise](https://mise.jdx.dev/)，請啟用 `tuist` 於 post-action 環境中：

```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
```

> [!TIP]
> **Mise 路徑解析**
>
> 你環境中的 `PATH` 不會被 scheme post action 繼承，因此請使用 Mise 的絕對路徑。這取決於你安裝 Mise 的方式。建置設定應從目標繼承，以便 `mise` 能夠從 `$SRCROOT`.

若使用 [Homebrew](https://brew.sh/)，請將 Homebrew 路徑新增至 post-action 環境中：

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
tuist inspect build
```

登入後，本機建置將被追蹤，並可在 Tuist 儀表板中查看：

> [!TIP]
> 若要快速存取儀表板，請執行 `tuist project show --web` 從 CLI。

![包含建置洞察的儀表板](/images/guides/features/build-insights/builds-dashboard.png)

<!-- @snippet: ./_xcode-ci -->

<!-- @snippet: ./_xcode-network-trusted -->

<!-- @snippet: ./_xcode-machine-metrics -->

<!-- @snippet: ./_xcode-actor-claim -->

<!-- @snippet: ./_xcode-custom-metadata -->
