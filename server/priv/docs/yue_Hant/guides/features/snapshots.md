---
{
  "title": "快照",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "捕捉 Xcode 同 Gradle 專案嘅視覺回歸：Tuist 會儲存你嘅快照圖片，將每個 pull request 同基準比較，並允許你喺儀表板或 pull request 批准或拒絕變更。"
}
---
# 快照 {#snapshots}

> [!重要]
> **僅限邀請**
>
> 快照功能目前僅限邀請使用。 [聯絡我們](mailto:contact@tuist.dev) 或喺 [Discord 社群](https://discord.gg/VDX5Tq8x99) 通知我哋，為你的帳戶申請存取權限。

快照測試會將你的 UI 渲染成圖片，並同參考圖片比較，以捕捉視覺回歸。你唔需要將參考圖片 commit 到 repository，而係將每次測試執行渲染嘅圖片上傳到 Tuist。Tuist 會將佢哋同 **基準**, 比較，喺儀表板顯示變更內容，並喺有人批准變更前令執行失敗。

- Git 入面冇參考圖片，所以 checkout 保持細小，亦冇人需要解決 PNG 檔案嘅衝突。
- 審查員可以喺程式碼旁邊睇到變更：並排顯示、以 diff 形式，或者使用抹除或洋蔥皮重疊效果。
- 變更可以喺儀表板或 pull request 中被批准或拒絕，一旦 branch 合併，批准嘅內容就會成為新嘅基準。

## 運作原理 {#how-it-works}

1. 你的測試會渲染圖片，例如每個 SwiftUI 或 Compose 預覽。
2. Tuist CLI 或 Gradle 外掛程式會將佢哋上傳為當前 commit 嘅 **快照建置** 。
3. Tuist 會選擇基準：即你的 branch 開始時，預設 branch 喺該 commit 嘅建置。
4. 每張圖片都會同其基準比較，並標記為已變更、已新增、已移除或無變更。
5. 建置會獲得一個裁決：

| 裁決 | 執行 | 情況 |
| --- | --- | --- |
| 基準 | 通過 | 呢個 build 嚟自預設分支，所以之後嘅 build 都會同佢比較。佢嘅頁面會顯示呢個 commit 相比上一次改咗啲咩。 |
| 已通過 | 通過 | 冇圖片變更或被移除。新圖片無需審查。 |
| 需要審查 | 失敗 | 圖片已變更或被移除，且尚未有人審查。 |
| 已批准 | 通過 | 有人已批准變更。 |
| 已拒絕 | 失敗 | 有人拒絕了變更。 |

構建會喺同一個 **集合**, ，例如 `ios-iphone` 或 `android-phone`。每個裝置設定使用一個集合，確保以唔同大小渲染嘅圖像唔會互相比較。

## 設定 {#set-up}

為你嘅專案揀選整合方式：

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

> [!TIP]
> **喺 Tuist Runners 上最快**
>
> 喺 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link> 上，快照圖片會儲存喺 Runner 本身嘅儲存空間，所以上傳同基準下載唔使等待預設儲存空間。首次建立 5,000 張圖片嘅基準只需約 13 秒，而唔係 46 秒。

## 喺儀表板檢視變更 {#dashboard}

每個快照構建都有個頁面位於 **測試 → 快照** 你專案嘅儀表板入面。佢會顯示構建嘅裁決、分支、提交、PR 同基準，並按狀態同群組列出圖像。使用 **批准變更** 或 **拒絕變更** 嚟檢視構建。你之後可以更改審批。

![需要審閱嘅快照構建，顯示已變更嘅圖像同其基準並排對比](/images/guides/features/snapshots/review.png)

切換 **並排**, **，**, 差異 **（會突顯變更嘅像素）、**, 擦除 **（喺基準同新圖像之間滑動），同埋**, 洋蔥

![（將兩者淡入淡出）。每張圖像都可以全螢幕打開。](/images/guides/features/snapshots/wipe.png)

## 擦除模式，喺基準同新圖像之間滑動 {#pull-request}

安裝 <.localized_link href="/guides/integrations/gitforge/github">GitHub app</.localized_link> 後，每個 pull request 嘅 snapshot build 都會產生一個名為 `tuist/snapshots (<set>)` 嘅 check。當變更需要 review，或者被 reviewer 拒絕時，如果呢個 check 係必須嘅，佢就會顯示失敗並阻止 merge：

![Pull request 嘅 merge box 顯示 snapshots check 失敗，因為變更被拒絕](/images/guides/features/snapshots/github-pr-checks.png)

PR 嘅合併框顯示快照檢查失敗，因為變更被拒絕

![呢個檢查會計算集合中已變更、新增同移除嘅圖像數量，並連結到儀表板中嘅構建。你可以喺檢查頁面批准或拒絕變更，無需離開 GitHub。檢查會更新審閱者嘅名稱，被拒絕嘅構建之後仍然可以被批准。](/images/guides/features/snapshots/github-check-run.png)

變更被拒絕後 GitHub 上嘅快照檢查，附帶批准按鈕', '批准唔會重新執行你嘅測試：佢只會令檢查通過。同一分支嘅後續構建會保留批准狀態，只要佢哋有完全相同嘅變更，所以重新執行 CI 或者推送冇觸及已審閱圖像嘅提交都會通過。圖像嘅任何其他變更都需要重新審閱。分支合併後，預設分支嘅構建就會成為新嘅基準。
