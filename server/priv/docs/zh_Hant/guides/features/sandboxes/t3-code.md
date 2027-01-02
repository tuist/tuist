---
{
  "title": "T3 Code",
  "titleTemplate": ":title · 沙盒 · 功能 · 指南 · Tuist",
  "description": "在 Tuist Linux 與 macOS 沙盒上執行 T3 Code，它們在 T3 Code 中會顯示為 Tuist Linux 與 Tuist macOS。"
}
---
# T3 Code {#t3-code}

執行 [T3 Code](https://t3.codes) 在 Tuist <.localized_link href="/guides/features/sandboxes">沙盒</.localized_link>上執行，讓你的 AI 代理及其執行緒存在於你維護的機器上，而非本機電腦。在 T3 Code 中，它們會顯示為 **Tuist Linux** 與 **Tuist macOS**, 與你自己的電腦並列，在啟動執行緒時選擇一個。Linux 沙盒是<.localized_link href="/guides/features/sandboxes#persistent">持久</.localized_link>的：在沒有 T3 Code 視窗連線時會休眠，再次開啟 T3 Code 時會喚醒。Mac 適用於需要 Xcode 的工作。

## 需求 {#requirements}

- 本機電腦需安裝 Node.js 22.19 或更新版本。
- T3 Code 桌面應用程式或任何瀏覽器。
- 具備沙盒功能的 Tuist 帳號。使用 `tuist auth login` 登入，或將 `TUIST_TOKEN` 設定為具備 `account:sandboxes:write` 權限範圍的<.localized_link href="/guides/server/authentication#account-tokens">帳號權杖</.localized_link>。

## 將沙盒新增至桌面應用程式 {#ssh}

桌面應用程式透過 SSH 連線到其他機器，而 Tuist 沙盒可作為這類機器運作。執行此命令一次：

```bash
npx --yes @tuist/t3-sandbox ssh --platform all
```

它會建立一個名為 `t3-code-<your handle>` 的持久化 Linux 沙盒，以及一個名為 `t3-code-<your handle>-macos` 的 Mac，將 `tuist-linux` 和 `tuist-macos` 主機新增至你的 `~/.ssh/config`，並連線至每個沙盒以確認其運作正常。首次執行時，`ssh` 會要求你接受主機金鑰，如果你的 SSH 金鑰尚未新增至 Tuist 設定檔，它會顯示一個新增連結；<.localized_link href="/guides/features/sandboxes#ssh">透過 SSH 連線</.localized_link> 頁面提供可用比對的指紋。

接著，在 T3 Code 中開啟 **設定 > 環境**, 選擇 **新增環境 > SSH** 並選擇 `tuist-linux` 或 `tuist-macos`。T3 Code 會在沙盒中安裝並啟動其伺服器，並透過 SSH 連線存取它，因此沒有任何內容是公開的，也沒有配對連結。

- **在 T3 Code 連線期間，沙盒會保持喚醒狀態**, 並由你支付費用。中斷連線後，它在閒置時會暫停。
- **T3 Code 在連線時會將其喚醒**, 在 Linux 和 macOS 上皆然。休眠了一段時間的 Mac 可能需要幾分鐘才能恢復。
- **結束 T3 Code 會停止沙盒中的伺服器**, 以及在其中執行的代理程式。執行緒和檔案會保留。若要在結束 T3 Code 後讓代理程式繼續運作，請改為使用連結開啟 T3 Code，如下所述。

`--platform`, `--name`, `--retention-days` 和 `--account` 的運作方式與 `open` 相同。使用其他名稱的沙盒會獲得如 `tuist-linux-my-app` 這樣的主機名稱.

## 使用連結開啟 T3 Code {#open}

若要在瀏覽器、手機或結束 T3 Code 後仍繼續運作的代理程式中使用，請在沙盒中執行伺服器並與之配對：

```bash
npx --yes @tuist/t3-sandbox open --platform all
```

首次執行時，這會建立一個名為 `t3-code-<your handle>` 的持久化 Linux 沙盒和一個名為 `t3-code-<your handle>-macos` 的 Mac，在這兩者中安裝 T3 Code 並啟動其伺服器，大約需要半分鐘。接著，它會開啟與每個沙盒配對的 T3 Code 應用程式。它也會印出改為配對瀏覽器的連結。每個配對連結僅能使用一次。使用預設的 `--platform linux` 或 `--platform macos` 只會開啟其中一個。

在另一台裝置上再次執行，或在移除配對後重新執行，即可再次配對。它會重複使用相同的沙盒與伺服器，只需一兩秒鐘。

如果你屬於多個 Tuist 帳號，請新增 `--account <handle>` 或設定 `TUIST_ACCOUNT_HANDLE`。其他選項：

- `--name <name>` 會使用另一個沙盒，例如每個專案一個。使用 `--platform all` 時，Mac 會獲得加上 `-macos` 後綴的名稱。0.4.1 及更早版本將沙盒命名為 `t3-code` 和 `t3-code-macos`；傳入該名稱即可繼續使用，或刪除你建立的沙盒。
- `--retention-days <days>` 會在 Linux 沙盒休眠指定天數且未被喚醒後將其刪除。
- `--restart` 會重新啟動正在執行的 T3 Code 伺服器，例如為其提供新的代理憑證。已配對的客戶端會保持配對狀態。
- `--no-open` 僅印出連結，而 `--json` 則以 JSON 格式印出。

## 登入你的代理 {#agents}

新的沙盒沒有任何代理登入，因此 T3 Code 會要求你設定一個。請選擇 **設定** 在 T3 Code 設定中 Claude、Codex 或其他代理旁邊的選項，並從那裡登入；這在沙盒上的運作方式與在本機電腦上相同。

若要在 `open` 中為 Claude 略過該步驟，請在執行 `open` 前設定 `ANTHROPIC_API_KEY`，或是 `claude setup-token` 為 Claude 訂閱所印出的 `CLAUDE_CODE_OAUTH_TOKEN`。Tuist 會將其傳遞給它啟動的 T3 Code 伺服器且不會儲存，但 [你組織中的其他成員可以在沙盒中讀取它](#security) 預設情況下。新增 `--restart` 以將其傳遞給已在執行的伺服器。T3 Code 會執行自己的 Codex 副本，該副本會忽略 `OPENAI_API_KEY`，因此請從 T3 Code 登入 Codex。

## 使用連結休眠與喚醒 {#sleep}

在 Linux 上：

- **關閉 T3 Code 可讓沙盒進入休眠。** 只要有任何 T3 Code 視窗保持連線，沙盒就會保持喚醒狀態並產生費用。當所有視窗都關閉後，它會暫停，幾個小時後其記憶體和檔案會移至儲存空間。
- **開啟 T3 Code 即可將其喚醒。** 暫停的沙盒能在不到一秒內回應；儲存在儲存空間中的沙盒則約需 15 秒。T3 Code 伺服器在這兩種狀態下都會持續運作，其執行緒和代理程式會保留在你離開時的位置。
- **每次最多執行 24 小時。** 若連續 24 小時未暫停，即使 T3 Code 保持開啟，沙盒也會暫停，且下一個請求會將其喚醒。

在 macOS 上：

- **Mac 會執行 T3 Code 6 小時** 從 `open` 啟動其伺服器開始計算，且無論 T3 Code 是否開啟，你都需要為此付費。
- **接著它會與檔案一起休眠。** 其儲存庫和 T3 Code 的執行緒會保留 30 天；Mac 會與 CI 共用其主機，因此其執行中的處理程序不會被保留。
- **執行 `open --platform macos` 以恢復它。** 這大約需要一到兩分鐘，並再次啟動 T3 Code 伺服器。T3 Code 會保持配對狀態，因此應用程式無需新連結即可重新連線。在此之前，T3 Code 會將 Tuist macOS 顯示為離線：開啟 T3 Code 不會喚醒 Mac。

## 安全性 {#security}

**預設情況下，組織中每個可以使用其沙盒的成員都可以在你的沙盒中執行指令**, ，因此可以讀取其中的內容：`open` 傳遞給伺服器的 Claude 憑證、你從 T3 Code 登入時使用的憑證、你的儲存庫和你的對話串。他們還可以變更在其中執行的內容。在將個人憑證放入沙盒之前，請要求組織管理員開啟 <.localized_link href="/guides/features/sandboxes#creator-only">將沙盒存取權限限制為僅建立者</.localized_link>，或使用你的個人帳戶。如果你已經在沒有該設定的組織中使用過，請將憑證視為已共享並予以更換。

`open` 和 `ssh` 僅使用你建立的沙盒，並拒絕使用他人建立的同名沙盒。使用帳戶權杖建立的沙盒會被視為由所有持有該權杖的人建立，因此請使用 `tuist auth login` 登入，而不是共享權杖。在啟動伺服器之前，`open` 會安裝全新的 T3 Code 副本，並根據發布版本的檢查碼進行驗證。

透過 [SSH](#ssh)，只有能存取沙盒的成員可以連線，且 T3 Code 沒有 URL。

使用 `open` 時，每個沙盒的 T3 Code URL 是公開的，因為 T3 Code 應用程式無法登入 Tuist，且它接受來自其他來源的請求，因為 T3 Code 應用程式從其自身的視窗連線。任何擁有 Linux URL 的人都可以喚醒由你付費的沙盒，但 T3 Code 僅允許透過一次性連結配對的客戶端進入。請保持配對連結私密，並在 T3 Code 的設定中移除不再使用的配對。T3 Code 會將每個配對客戶端的位址顯示為 `127.0.0.1`，因為 Tuist 是從沙盒內部連線到它的。

## 刪除沙盒 {#delete}

```bash
npx --yes @tuist/t3-sandbox delete --platform all
```

這會刪除沙盒，包含 T3 Code 的執行緒以及你複製到其中的所有內容，以及 `~/.ssh/config` 中的主機. `--platform` 和 `--name` 選擇它們的方式與 `open` 相同.
