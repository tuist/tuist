---
{
  "title": "Buildkite",
  "titleTemplate": ":title · CI 供應商 · Runners · 功能 · 指南 · Tuist",
  "description": "在 Tuist Runners 上執行你的第一個 Buildkite 作業：連接你的叢集，以 Tuist 設定檔命名佇列，並從步驟中指定它。"
}
---
# Buildkite {#buildkite}

Tuist 會監控 Buildkite 叢集中的自建佇列，並在執行個體群上執行找到的作業。你的管線仍繼續在 Buildkite 上執行，只有運算資源會改變。在執行個體群上執行作業需要進行三項變更：連接你的叢集、以 Tuist <.localized_link href="/guides/features/runners/profiles">設定檔</.localized_link>命名佇列，並從步驟中指定它。

1. **連接你的叢集** 在 Buildkite 中，開啟你的叢集，前往 **Agent Tokens**, 並建立權杖，它會以 `bkct_` 開頭。在 Tuist 儀表板中，前往 **設定 → 整合**, 選擇 **連接** Buildkite 卡片上的選項，並輸入你的組織代稱與權杖。權杖會加密儲存且不會再次顯示。若日後需要變更組織或輪換權杖，請編輯卡片上的欄位並選擇 **儲存變更**. Tuist 會在一分鐘內開始監控該叢集。
2. **以 Tuist 設定檔命名佇列** 每個啟用的帳號一開始都有兩個準備好的 <.localized_link href="/guides/features/runners/profiles">設定檔</.localized_link>, `linux` 和 `macos`，當作業的佇列金鑰符合設定檔的標籤時，就會被接取執行。在你的叢集中建立以 `tuist-linux` 和 `tuist-macos` 為金鑰的自建佇列，然後從步驟中指定其中一個：

   ```yaml
   # .buildkite/pipeline.yml
   steps:
     - label: "Test"
       command: tuist test
       agents:
         queue: tuist-macos # or tuist-linux
   ```

3. **推送並監控** 作業會進入佇列、由執行器接取，並將串流傳回 **Runners** Tuist 儀表板的區段，你可以在此追蹤其日誌、步驟和機器指標。執行器會從作業內部使用僅限於該作業的憑證來傳送日誌，因此不需要 Buildkite API 權杖。

## 暫停與中斷連接 {#pausing-and-disconnecting}

暫停 Buildkite 佇列的派發，可阻止 Tuist 從中接取新作業。已在執行的作業不受影響。

在 **設定 → 整合** 下的 Buildkite 卡片上中斷叢集連接，可讓 Tuist 完全停止監控。

## 快取磁碟區 {#cache-volumes}

使用<.localized_link href="/guides/features/runners/cache-volumes">快取磁碟區</.localized_link>在作業之間保留 Xcode、模組和 Gradle 快取及其他目錄。請在 checkout 之後、使用這些目錄的指令之前新增它們。
