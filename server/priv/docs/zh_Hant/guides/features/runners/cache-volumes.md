---
{
  "title": "快取磁碟區",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "在 GitHub Actions、Buildkite 和 GitLab CI 的 Tuist Linux 或 macOS runner 任務之間，保留 Xcode、模組和 Gradle 快取以及任何其他目錄。"
}
---
# 快取磁碟區 {#cache-volumes}

Tuist runner 可以在任務之間保留快取，讓全新的 runner 啟動時即處於預熱狀態。
每個任務都會獲得最新儲存內容的私人可寫入副本。

- **受管理的快取** 保留 Xcode 編譯快取、Tuist 的模組快取以及
  Gradle 快取，每個只需一個步驟。Tuist 知道每個快取的位置並
  將其保留在自身的儲存空間中。
- **自訂磁碟區** 保留任何其他目錄，例如套件管理員的
  下載快取，使用你選擇的鍵值。

在 checkout 之後及使用快取的指令之前新增這些步驟。在
非 Tuist runner 上它們不會執行任何操作，且快取問題永遠不會
導致任務失敗：該步驟會記錄警告，且任務會以空的
快取繼續執行。

> [!NOTE]
> macOS 27 上的 runner 尚未掛接快取磁碟區或快取的 checkout。它們的
> 快取步驟會記錄警告，且任務會以空快取繼續執行，並且
> `actions/checkout` 會照常複製儲存庫。

## 受管理的快取 {#managed-caches}

這些步驟僅決定快取的存放位置。請保留你現有的快取設定：
`tuist setup cache` 或開啟編譯快取的建置設定（請參閱
<.localized_link href="/guides/features/cache/xcode-cache">Xcode 快取指南</.localized_link>),
中模組快取的身分驗證，以及
<.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradle 外掛程式</.localized_link> 中 Gradle 的遠端建置快取。
在 GitLab CI 中，請使用 `!reference` 組合片段，因為 `extends` 會取代
`before_script`.

### Xcode 快取 {#xcode-cache}

在 macOS runner 上保留 Xcode 編譯快取的儲存區。

::: code-group

```yaml [GitHub Actions]
jobs:
  build:
    runs-on: tuist-macos
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/xcode-cache@v1
      - run: xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```

```yaml [Buildkite]
steps:
  - label: Build
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/xcode-cache-gitlab/v1/xcode-cache.yml

build:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-xcode-cache, before_script]
  script:
    - xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```
<!-- -->
:::

#### 透過遠端快取分享 {#xcode-remote-cache}

磁區會將編譯輸出保留在執行器上，因此只有還原
熱磁區的作業才能重複使用。若要在執行器之間以及與開發者
機器之間分享，請同時開啟 Tuist 的
<.localized_link href="/guides/features/cache/xcode-cache">遠端 Xcode 快取</.localized_link>:
在 `Tuist.swift` 中設定 `enableCaching` 並執行 `tuist setup cache`，在
建置前。`tuist generate` 會新增快取設定；若 Tuist 未對專案
自動生成，請手動加入 `tuist setup cache` 輸出的設定。

::: code-group

```yaml [GitHub Actions]
jobs:
  build:
    runs-on: tuist-macos
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/xcode-cache@v1
      - uses: jdx/mise-action@v4
      - run: tuist auth login
      - run: tuist setup cache
      - run: tuist generate --no-open
      - run: tuist test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: |
      mise install
      tuist auth login
      tuist setup cache
      tuist generate --no-open
      tuist test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/xcode-cache-gitlab/v1/xcode-cache.yml

test:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-xcode-cache, before_script]
  script:
    - mise install
    - tuist auth login
    - tuist setup cache
    - tuist generate --no-open
    - tuist test
```
<!-- -->
:::

儲存區會保留在磁區上：還原熱磁區的作業會在本機端重複使用它
，而從空磁區開始的作業則會從
遠端快取取得輸出。在儲存磁區前，執行器最多會等待兩分鐘
讓作業的上傳完成並到達遠端快取，因此儲存的儲存區絕不會包含
遠端快取中不存在的輸出。若上傳未及時完成，
作業對磁區的變更將被捨棄。若僅從 CI 上傳，請參閱
<.localized_link href="/guides/features/cache/xcode-cache#cache-upload-policy">快取上傳政策</.localized_link>.

### 模組快取 {#module-cache}

在 macOS runner 上保留 Tuist 的本機快取：
<.localized_link href="/guides/features/cache/module-cache">模組快取</.localized_link> 二進位檔、編譯後的資訊清單、外掛程式和選擇性測試結果。

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-macos
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/module-cache@v1
      - uses: jdx/mise-action@v4
      - run: tuist auth login
      - run: tuist install
      - run: tuist generate --no-open
      - run: tuist test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-macos
    plugins:
      - tuist/module-cache#v1: ~
    command: |
      mise install
      tuist auth login
      tuist install
      tuist generate --no-open
      tuist test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/module-cache-gitlab/v1/module-cache.yml

test:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-module-cache, before_script]
  script:
    - mise install
    - tuist auth login
    - tuist install
    - tuist generate --no-open
    - tuist test
```
<!-- -->
:::

### 為每個應用程式分離快取 {#separate-caches-per-app}

同一儲存庫的任務會共用其 Xcode 快取和模組快取。當任務
建置不同的應用程式時，請使用 `key` 為每個應用程式指定專屬快取，這樣任務就會還原
其應用程式所填入的快取。每個鍵值都是獨立的磁碟區，即 `tuist-xcode-<key>` 或
`tuist-module-<key>`，具有各自的容量、儲存和保留設定。鍵值最多可達
64 個字母、數字、`.`, `_` 或 `-`；未指定鍵值的任務則繼續共用
預設快取。

::: code-group

```yaml [GitHub Actions]
- uses: tuist/xcode-cache@v1
  with:
    key: rider
```

```yaml [Buildkite]
plugins:
  - tuist/xcode-cache#v1:
      key: rider
```

```yaml [GitLab CI]
build-rider:
  variables:
    TUIST_XCODE_CACHE_KEY: rider
```
<!-- -->
:::

模組快取接受相同的輸入 (在 GitLab CI 中為 `TUIST_MODULE_CACHE_KEY`)。
不支援金鑰的 Runner 映像檔會發出警告並使用共用快取。

### Gradle 快取 {#gradle-cache}

保留 Linux 上 Gradle 使用者主目錄下的 `caches` 與 `wrapper` 目錄，並
macOS 執行器的相依性、轉換後的 jar 檔、編譯後的建置腳本，以及
Gradle 發行版。如果你使用了自訂步驟，請在該步驟前設定 `GRADLE_USER_HOME`，並關閉對這些目錄的其他快取機制，例如在
並關閉這些目錄的其他快取，例如 `cache: gradle` 在
`actions/setup-java`.

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: '21'
      - uses: tuist/gradle-cache@v1
      - run: ./gradlew test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-linux
    plugins:
      - tuist/gradle-cache#v1: ~
    command: ./gradlew test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/gradle-cache-gitlab/v1/gradle-cache.yml

test:
  tags: [tuist-linux]
  before_script:
    - !reference [.tuist-gradle-cache, before_script]
  script:
    - ./gradlew test
```
<!-- -->
:::

Gradle 快取也需要 `key`（在 GitLab CI 中為 `TUIST_GRADLE_CACHE_KEY`），因此
同一儲存庫的專案會保留各自的快取（`tuist-gradle-<key>`）。Gradle
僅在其 daemon 停止時清理使用者主目錄，因此該步驟會讓 job 的
首次建置進行清理，而不干預後續的建置。

## 自訂磁碟區 {#custom-volumes}

選擇穩定的 `key` 和 `path`，然後在安裝前掛載磁碟區
寫入相同目錄的成品還原機制。若要保留多個目錄
於單一磁碟區中，請參閱
單一磁碟區中的多個目錄
[一個磁碟區可以容納多個目錄。在 GitHub Actions 中，每行列出一個路徑；](#several-directories-in-one-volume).

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: npm
          path: ~/.npm
      - run: npm ci
      - run: npm test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-linux
    plugins:
      - tuist/cache-volume#v1:
          volumes:
            - key: npm
              path: ~/.npm
    command: |
      npm ci
      npm test
```

```yaml [GitLab CI]
test:
  tags: [tuist-linux]
  before_script:
    - tuist-cache-volume --key npm --path ~/.npm
  script:
    - npm ci
    - npm test
```
<!-- -->
:::

### 一個磁碟區可以容納多個目錄。在 GitHub Actions 中，每行列出一個路徑； {#several-directories-in-one-volume}

一個磁碟區可以包含多個目錄。在 GitHub Actions 中，每
行；在 Buildkite 中，將 `path` 設定為清單；在 GitLab CI 中，每個傳遞一次 `--path`
::: code-group

::: code-group

```yaml [GitHub Actions]
jobs:
  lint:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: python-tools
          path: |
            ~/.cache/pip
            ~/.cache/pre-commit
      - run: pip install pre-commit
      - run: pre-commit run --all-files
```

```yaml [Buildkite]
steps:
  - label: Lint
    agents:
      queue: tuist-linux
    plugins:
      - tuist/cache-volume#v1:
          volumes:
            - key: python-tools
              path:
                - ~/.cache/pip
                - ~/.cache/pre-commit
    command: |
      pip install pre-commit
      pre-commit run --all-files
```

```yaml [GitLab CI]
lint:
  tags: [tuist-linux]
  before_script:
    - tuist-cache-volume --key python-tools --path ~/.cache/pip --path ~/.cache/pre-commit
  script:
    - pip install pre-commit
    - pre-commit run --all-files
```
<!-- -->
:::

- **所有路徑共用磁碟區的容量，並一起還原** 與儲存。
  將小型且相關的目錄分組。
- **為大型或快速變動的目錄** 配置專屬磁碟區。
  禁止巢狀。
- **同一磁碟區中的路徑不得互相包含。** 變更列表會導致冷啟動。
- **每個路徑都儲存在其專屬目錄中** ，該目錄位於磁碟區內，並依據路徑的寫法來識別。在
  單一路徑與多個路徑之間切換，或是新增、移除或重寫路徑，都會變更該
  配置：變更後的第一個工作會針對受影響的路徑以冷啟動方式執行。
  不再列出的路徑內容會保留在磁碟區中，直到你
  將其刪除為止。
  金鑰的運作方式

### 金鑰用於命名一個隨時間變化的磁碟區；它不是固定 {#how-keys-work}

金鑰用於命名隨時間變動的儲存區，而非固定
快照的名稱，例如 `actions/cache` 的 key。

- **每個 key 對應一個磁碟區。** 每個 key 的作用範圍限於儲存庫（在 Buildkite 中，
  為 pipeline；在 GitLab CI 中，為專案）、平台、CPU 架構和使用者。
  每個掛載它的 job 都會從最新儲存的內容開始，且符合條件的
  job 會將其變更儲存回同一個磁碟區。
- **保持 key 穩定。** 不要在 key 中加入版本或 lockfile 雜湊值。使用
  `actions/cache` 時，類似 `deps-${{ hashFiles('Package.resolved') }}` 的 key
  會在每次變更時建立新項目，而 `restore-keys` 會退回使用較舊的
  項目。在這裡，新 key 代表一個全新的空磁碟區：每次變更後的第一個 job
  會從零開始，而舊磁碟區會保留直到過期。請保持 key
  不變，讓你的工具更新內容；套件管理程式會重複使用任何
  仍然有效的內容。
- **沒有部分相符。** 沒有 restore keys。尚未
  儲存的 key 會從空磁碟區開始。
- **以 `tuist-` 開頭的 key 為** Tuist 自身快取所保留，並且在
  磁碟區掛載前會被拒絕。
- **刻意重新開始。** 變更 key 或刪除磁碟區，當你
  希望 job 從空狀態開始時。
- **將 `tuist-` key 留給 Tuist。** 受管理的快取會使用以
  `tuist-` 開頭的 key，因此請為自己的磁碟區選擇不同的名稱。

在 Linux 上，路徑會掛載為一般目錄，因此工具可以使用其慣用位置，
例如 `deps`、, `_build` 和 `node_modules`。請保留一般的 `.gitignore` 規則。
在 macOS 上，路徑為符號連結：使用下載快取（例如 `~/.npm`、;
`node_modules`）以及會取代其快取目錄的工具，
皆不支援。請在 `.gitignore` 中忽略沒有尾隨斜線的工作區連結。.

## 儲存變更 {#saving-changes}

受管理的快取與自訂卷會儲存來自
你自己倉庫中任何分支的成功作業變更：

| 提供者 | 儲存變更的作業 |
| --- | --- |
| GitHub Actions | 來自儲存庫本身的 Push、排程、手動觸發、Pull Request 與合併佇列作業 |
| Buildkite | 管線倉庫的 Webhook 與排程建置，包含其拉取請求 |
| GitLab CI | 專案的推送、排程與 Web 管線，以及在連線具有 <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci#merge-request-pipelines">API 存取權杖</.localized_link> 時，其自身的合併請求管線 |

其他作業可以使用快取，但其變更會被捨棄。這些作業包括
fork 的 Pull Request、建置 fork 之 Pull Request 的合併佇列作業、
`pull_request_target` 作業、從
API 或儀表板啟動的 Buildkite 建置、來自 fork 的 GitLab 合併請求、合併列車
建置單一請求的管線、沒有 API 存取權杖的 GitLab 合併請求，以及 Buildkite 和 GitLab 的標籤建置。在 GitHub Actions 上，
標籤推送的作業會像分支推送的作業一樣儲存。未變更卷的作業會保留已儲存的
版本。你可以在 Runner 設定檔中縮小儲存變更的分支範圍；請參閱
[選擇要儲存變更的分支](#choose-which-branches-save).

並行作業會獨立運作；不同作業的變更不會合併。
切勿快取憑證或不可取代的資料。

### 選擇要儲存變更的分支 {#choose-which-branches-save}

你可以變更哪些分支會儲存受管理的快取與自訂卷。開啟
**Runners → 設定檔**, 你的作業所使用的設定檔，並展開 **儲存快取
來源**. 作業會使用其請求的設定檔：在 GitHub Actions 的 `runs-on:` 中、作為
Buildkite 的佇列，或在 GitLab CI 的 `tags:` 中。這些設定會套用於該設定檔上作業使用的每個
卷，包括後續建立的卷。

![展開「儲存快取來源」區段的 Runner 設定檔表單，已開啟「預設分支」，並新增 develop 與 release/* 為額外分支](/images/guides/features/runners/save-cache-from.png)

預設情況下，倉庫中每個成功的作業都會儲存其變更。若要僅
從部分分支儲存，請開啟 **限制為特定分支**:

- **預設分支** 可讓各倉庫預設分支上的作業進行儲存。將其
  關閉則僅從額外分支進行儲存。
- 在 **額外分支**, 下，新增最多 20 個也會儲存的分支名稱。使用
  `*` 作為萬用字元：`release/*` 會比對 `release/1.0`.

下列列出的作業 [儲存變更](#saving-changes) 會在以下情況儲存其變更
其分支相符。在 GitHub Actions 的 push 和手動觸發執行中，標籤
若名稱相符也會被比對。

啟用 **限制為特定分支** 後，GitHub Actions 合併佇列作業僅儲存
當額外分支指定佇列名稱時，如 `gh-readonly-queue/*` 的做法；單獨的 `*`
並不會包含這些作業。當任何佇列中的 Pull
Request 來自 fork，或當 Tuist 無法向 GitHub 確認
沒有任何請求來自 fork。

其他分支上的作業仍可使用快取，但其變更會被
捨棄。永不儲存的作業（例如 fork 的 pull request）也不會在
相符的分支上儲存。縮小這些設定範圍或刪除設定檔
會捨棄不再允許的暫存變更；刪除的設定檔會回復為
從每個分支儲存。

## 容量與保留期限 {#capacity-and-retention}

Xcode 快取的初始容量為 **30 GB**. 模組快取、Gradle 快取以及
每個自訂磁區區的初始容量為 **20 GB**. 設定大小以指定快取或磁區區
其他容量，即 `1gb` 到 `100gb` 之間的整數 GB 值:

::: code-group

```yaml [GitHub Actions]
- uses: tuist/xcode-cache@v1
  with:
    size: 50gb
- uses: tuist/module-cache@v1
  with:
    size: 40gb
```

```yaml [Buildkite]
plugins:
  - tuist/xcode-cache#v1:
      size: 50gb
  - tuist/module-cache#v1:
      size: 40gb
```

```yaml [GitLab CI]
build:
  variables:
    TUIST_XCODE_CACHE_SIZE: 50gb
    TUIST_MODULE_CACHE_SIZE: 40gb
```
<!-- -->
:::

Gradle 快取和自訂磁區區接受相同的 `size` 輸入
(`TUIST_GRADLE_CACHE_SIZE` 和 `TUIST_VOLUME_SIZE` 用於 GitLab CI，`--size` 用於
`tuist-cache-volume`).
較大的設定會從下一個作業開始擴充磁區區並保留其內容。
較小的設定則在磁區區下次刪除或過期後生效。當作業要求
同一快取的不同大小時，會套用最大值，因此請將每個大小宣告於
同一處。

它們全部會在 **7 天未掛接作業後過期**, ，且下一個作業
在過期後會以空的磁區區啟動。Tuist 會清理 Xcode 和模組
快取以符合其容量，而 Gradle 快取步驟會讓 Gradle 移除
每個 job 首次建置後閒置七天的項目。

自訂磁區區不會清理舊的相依性：請使用工具的清理設定
以保持較小容量。寫入已滿的磁區區可能會導致作業失敗。當儲存的
內容達到 **80%** 磁區區容量，且作業在
其上耗盡空間時，下一個作業會以空的磁區區啟動，且其變更會開始新的
儲存狀態。

## 檢查與刪除磁區區 {#inspecting-and-clearing-volumes}

開啟 **Runners → 磁碟區** 以檢查已用空間、快取命中率及作業歷史紀錄。
Xcode、模組和 Gradle 快取也會顯示在此處。

帳號管理員可以選取 **刪除磁碟區** 以移除磁碟區及其
已儲存的內容。執行中的作業會保留其私人副本，但無法將其儲存
回去，且下一個使用相同金鑰的作業會從空的磁碟區開始。
已刪除的磁碟區將不再顯示在列表中。

若要從終端機或工作流程刪除磁碟區，請查詢其 ID 並將其傳遞給
`tuist runner volume delete`:

```bash
tuist runner volume list --account my-org --name gradle-build-cache --json
tuist runner volume delete <volume-id> --account my-org --yes
```

相同的作業也可透過
[API](https://tuist.dev/api/docs#tag/runners) 為 `DELETE /api/accounts/{account_handle}/runners/volumes/{volume_id}`
以及透過 [MCP 伺服器](/guides/features/agentic-coding/mcp) 為
`delete_runner_volume`。這些方式皆需要帳號管理員權限或具備
 `account:runners:write` 權限範圍的權杖。
