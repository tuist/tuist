---
{
  "title": "快照",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "在 Xcode 和 Gradle 專案中捕捉視覺回歸：Tuist 會儲存你的快照圖片，將每個拉取請求與其基準進行比較，並讓你從儀表板或拉取請求中核准或拒絕變更。"
}
---
# 快照 {#snapshots}

> [!IMPORTANT]
> **僅限邀請**
>
> 快照功能目前僅限邀請使用。 [請聯絡我們](mailto:contact@tuist.dev) 或在 [Discord 社群](https://discord.gg/VDX5Tq8x99) 中向我們發送訊息，以申請帳號存取權限。

快照測試會將你的 UI 渲染為圖片，並將其與參考圖片進行比較，以捕捉視覺回歸。你無需將這些參考圖片提交至儲存庫，而是將每次測試執行渲染的圖片上傳至 Tuist。Tuist 會將其與 **基準**, 進行比較，在儀表板中顯示變更內容，並在有人核准變更前使該次執行失敗。

- Git 中沒有參考圖片，因此檢出保持精簡，且沒有人需要解決 PNG 檔案的衝突。
- 審查人員可以在程式碼旁邊看到變更：並排顯示、以差異形式顯示，或使用滑動或洋蔥皮重疊效果。
- 可在儀表板或拉取請求中核准或拒絕變更，一旦分支合併，核准的內容即成為新的基準。

## 運作方式 {#how-it-works}

1. 你的測試會渲染圖片，例如每個 SwiftUI 或 Compose 預覽。
2. Tuist CLI 或 Gradle 外掛程式會將它們作為 **目前提交的快照建置** 上傳。
3. Tuist 會選擇基準：你的分支所基於的提交處，預設分支的建置。
4. 每張圖片都會與其基準進行比較，並標記為已變更、已新增、已移除或無變更。
5. 建置會獲得一個判定結果：

| 判定 | 執行 | 條件 |
| --- | --- | --- |
| 基準 | 通過 | 此建置來自預設分支，因此後續的建置會以其為基準進行比較。其頁面會顯示該提交相對於前次提交的變更內容。 |
| 已通過 | 通過 | 沒有圖片被變更或移除。新圖片無需審查。 |
| 需要審查 | 失敗 | 圖片已變更或移除，且尚無人審查。 |
| 已核准 | 通過 | 有人已核准這些變更。 |
| 已拒絕 | 失敗 | 有人拒絕了這些變更。 |

建置會在同一個 **集合**, （例如 `ios-iphone` 或 `android-phone`）中進行比較。請為每個裝置設定使用一個集合，這樣不同尺寸渲染的影像就不會互相比較。

## 設定 {#set-up}

為你的專案選擇整合方式：

<.home_cards>
  <.home_card
    title="Xcode"
    details="Snapshot every SwiftUI preview of an Xcode project with tuist xcodebuild test."
    link="/guides/features/snapshots/xcode"
/>
  <.home_card
    title="Generated projects"
    details="Snapshot every SwiftUI preview of a Tuist generated project with tuist test."
    link="/guides/features/snapshots/generated-xcode-project"
/>
  <.home_card
    title="Gradle"
    details="Snapshot every Compose preview, or upload what Paparazzi and Roborazzi record, with the Tuist Gradle plugin."
    link="/guides/features/snapshots/gradle"
/>
</.home_cards>

> [提示]
> **在 Tuist Runners 上速度最快**
>
> 在 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> 上，快照影像會儲存在 Runner 自身的儲存空間中，因此上傳與基準下載無需等待預設儲存空間。首次建立 5,000 張影像的基準只需約 13 秒，而非 46 秒。

## 在儀表板中檢閱變更 {#dashboard}

每個快照建置在 **測試 → 快照** 的專案儀表板中都有一個專屬頁面。該頁面會顯示建置的裁決結果、分支、提交、拉取請求和基準，並按狀態和群組列出影像。請使用 **核准變更** 或 **拒絕變更** 來檢閱建置。你之後可以更改檢閱結果。

![需要檢閱的快照建置，顯示變更的影像與其基準並排對比](/images/guides/features/snapshots/review.png)

切換 **並排**, **差異**, （會突出顯示變更的像素）、 **擦除**, （在基準和新影像之間滑動）、以及 **洋蔥**, （將兩者淡入淡出）。每張影像都可以全螢幕開啟。

![擦除模式，在基準和新影像之間滑動](/images/guides/features/snapshots/wipe.png)

## 在拉取請求中檢閱變更 {#pull-request}

安裝 <.localized_link href="/guides/integrations/gitforge/github">GitHub 應用程式</.localized_link> 後，拉取請求的每個快照建置都會獲得一個名為 `tuist/snapshots (<set>)` 的檢查。當變更需要檢閱，或檢閱者拒絕變更後，如果該檢查是必需的，它將會失敗並阻擋合併：

![拉取請求的合併方塊，因為變更被拒絕而導致快照檢查失敗](/images/guides/features/snapshots/github-pr-checks.png)

該檢查會統計該集合中變更、新增和移除的影像數量，並連結至儀表板中的建置。你可以直接在檢查頁面核准或拒絕變更，無需離開 GitHub。檢查結果會更新顯示檢閱者的名稱，且被拒絕的建置之後仍可被核准。

![變更被拒絕後 GitHub 上的快照檢查，附有核准按鈕](/images/guides/features/snapshots/github-check-run.png)

核准不會重新執行測試，而是直接讓檢查通過。只要同一分支的後續建置具有完全相同的變更，就會保留核准狀態，因此重新執行 CI 或推送未觸及已檢閱影像的提交也會通過。對影像的任何其他變更都需要重新檢閱。一旦分支合併，預設分支的建置就會成為新的基準。
