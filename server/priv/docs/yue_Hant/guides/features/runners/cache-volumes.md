---
{
  "title": "快取磁碟區",
  "titleTemplate": ":title · 執行器 · 功能 · 指南 · Tuist",
  "description": "喺 GitHub Actions、Buildkite 同 GitLab CI 嘅 Tuist Linux 或 macOS 執行器工作之間，保留 Xcode、模組同 Gradle 快取，以及任何其他目錄。"
}
---
# 快取磁碟區 {#cache-volumes}

Tuist 執行器可以喺工作之間保留快取，令全新嘅執行器一啟動就有快取可用。
每個工作都會獲得最新儲存內容嘅專屬可寫入副本。

- **受管理快取** 保留 Xcode 編譯快取、Tuist 嘅模組快取同
  Gradle 快取，每個只需一個步驟。Tuist 知道每個快取嘅位置，並
  將其儲存喺自身嘅儲存空間內。
- **自訂儲存區** 保留任何其他目錄，例如套件管理器嘅
  下載快取，並使用你自訂嘅金鑰。

喺 checkout 之後同使用快取嘅指令之前加入呢啲步驟。喺
非 Tuist 執行器上，呢啲步驟唔會有任何作用，而且快取問題永遠
唔會導致工作失敗：步驟會記錄警告，工作會以空
快取繼續。

> [!NOTE]
> macOS 27 上嘅執行器仲未掛載快取磁碟區或快取 checkout。佢哋嘅
> 快取步驟會記錄警告，工作會以空快取繼續，而且
> `actions/checkout` 會如常複製儲存庫。

## 受管理快取 {#managed-caches}

呢啲步驟只係決定快取嘅位置。保留你現有嘅快取設定：
`tuist setup cache` 或開啟編譯快取嘅建置設定（請參閱
<.localized_link href="/guides/features/cache/xcode-cache">Xcode 快取指南</.localized_link>),
模組快取嘅驗證，以及
<.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradle 外掛程式</.localized_link> 設定 Gradle 遠端建置快取。
喺 GitLab CI 中，使用 `!reference` 組合片段，因為 `extends` 會取代
`before_script`.

### Xcode 快取 {#xcode-cache}

喺 macOS 執行器上保留 Xcode 編譯快取儲存區。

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

磁區會將編譯輸出保留喺 runner 上，所以只有還原咗
熱磁區嘅 job 先可以重用。要喺 runner 之間同開發者
機器之間分享，仲要開啟 Tuist 嘅
<.localized_link href="/guides/features/cache/xcode-cache">遠端 Xcode 快取</.localized_link>:
喺 `Tuist.swift` 設定 `enableCaching` 並執行 `tuist setup cache` 喺
 建構前。`tuist generate` 會加入快取設定；對於 Tuist 唔會處理嘅專案
生成嘅 project，請加入 `tuist setup cache` 輸出嘅設定。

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

Store 會保留喺磁區上：還原熱磁區嘅 job 會喺本機重用
，而由空磁區開始嘅 job 就會從
遠端快取讀取輸出。喺儲存磁區之前，runner 會等待最多兩分鐘
俾 job 嘅上傳到達遠端快取，所以儲存嘅 store 永遠唔會包含
遠端快取冇嘅輸出。如果上傳未喺限時內完成，
job 對磁區嘅改動就會被丟棄。要只從 CI 上傳，請參閱
<.localized_link href="/guides/features/cache/xcode-cache#cache-upload-policy">快取上傳政策</.localized_link>.

### 模組快取 {#module-cache}

喺 macOS 執行器上保留 Tuist 嘅本機快取：
<.localized_link href="/guides/features/cache/module-cache">模組快取</.localized_link> 二進位檔、編譯後嘅 manifest、外掛程式同選擇性測試結果。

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

### 每個應用程式獨立快取 {#separate-caches-per-app}

同一個儲存庫嘅工作會共用其 Xcode 快取同模組快取。當工作
建置唔同嘅應用程式時，請使用 `key` 為每個應用程式分配專屬快取，咁工作就會還原
其應用程式填入嘅快取。每個金鑰都係獨立嘅磁碟區，即 `tuist-xcode-<key>` 或
`tuist-module-<key>`，具有獨立嘅容量、儲存同保留設定。金鑰長度最多
為 64 個字母、數字、`.`, `_` 或 `-`；冇金鑰嘅工作會繼續共用
預設快取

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

模組快取會接收相同嘅輸入（GitLab CI 入面係 `TUIST_MODULE_CACHE_KEY`）。
唔支援 key 嘅 Runner 映像檔會發出警告，並使用共用快取。

### Gradle 快取 {#gradle-cache}

保留 `caches` 同 `wrapper` 目錄（位於 Linux 同
macOS runner 嘅 Gradle 用戶主目錄）：依賴、轉換後嘅 jar 檔、編譯後嘅建置腳本同
Gradle 發行版。如果你有使用自訂目錄，請喺步驟前設定 `GRADLE_USER_HOME`，
並關閉呢啲目錄嘅其他快取，例如 `cache: gradle` 喺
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

Gradle 快取同樣需要一個 `key`（GitLab CI 入面係 `TUIST_GRADLE_CACHE_KEY`），所以
同一個儲存庫嘅項目會保持獨立嘅快取（`tuist-gradle-<key>`）。Gradle
只會在 daemon 停止時先清理 user home，所以呢個步驟會改為清理 job 嘅
首次 build 並保留之後嘅 build 唔理。

## 自訂儲存區 {#custom-volumes}

揀一個穩定嘅 `key` 同 `path`，然後喺安裝
依賴項之前掛載儲存區。路徑必須為空或唔存在。移除任何寫入同一目錄嘅歸檔快取或
工件還原。要保留多個目錄
喺同一個儲存區入面，請參閱
[一個儲存區入面嘅多個目錄](#several-directories-in-one-volume).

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

### 一個儲存區入面嘅多個目錄 {#several-directories-in-one-volume}

一個儲存區可以容納多個目錄。喺 GitHub Actions 入面，每行列出一個路徑；
喺 Buildkite，將 `path` 設定為列表；喺 GitLab CI，每個目錄傳遞一次 `--path`；
目錄。空白行同周圍嘅空格會被忽略。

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

- **共用容量** 所有路徑共用儲存區嘅容量，並會一齊還原
  同儲存。
- **將細小且相關嘅目錄分組** 將大型或經常變動嘅目錄
  獨立成一個儲存區
- **禁止巢狀** 同一個儲存區入面嘅路徑唔可以互相包含。
- **更改列表會觸發冷啟動。** 每個路徑都會儲存喺儲存區入面自己嘅目錄中，
  由路徑嘅寫法識別。喺
  一個路徑同多個路徑之間切換，或者新增、移除或重寫路徑，都會改變呢個
  佈局：更改後嘅首個任務會喺受影响嘅路徑上冷啟動。
  唔再列出嘅路徑內容會保留喺儲存區入面，直到你
  刪除佢。

### Key 嘅運作方式 {#how-keys-work}

Key 會命名一個隨時間變化嘅儲存區；佢唔係固定
快照嘅名稱，例如 `actions/cache` key。

- **每個 key 一個 volume** 每個 key 嘅範圍限於 repository（喺 Buildkite 上，
  係 pipeline；喺 GitLab CI 上則係 project）、platform、CPU 架構同 user。
  每個掛載佢嘅 job 都會由最新儲存嘅內容開始，而符合條件嘅
  job 會將變更儲存返同一個 volume。
- **保持 key 穩定** 唔好將版本或 lockfile hash 放入 key。用
  `actions/cache` 時，好似 `deps-${{ hashFiles('Package.resolved') }}` 咁嘅 key
  會為每次變更建立新條目，而 `restore-keys` 會 fallback 到較舊嘅
  條目。但喺呢度，新 key 就係一個新嘅空 volume：每次變更後嘅首個 job
  都會由零開始，舊 volume 會保留到過期為止。保持 key
  不變，交畀你嘅工具去更新內容；package manager 會重用任何
  仍然有效嘅內容。
- **冇部分匹配** 冇 restore key。未
  儲存過嘅 key 會由空開始。
- **以 `tuist-` 開頭嘅 key 係預留** 畀 Tuist 自己嘅 cache，並且會
  喺 volume 掛載前被拒絕。
- **刻意重新開始** 更改 key 或刪除 volume，當你
  希望 job 由空開始時。
- **將 `tuist-` key 留畀 Tuist** 受管理嘅 cache 使用以
  `tuist-` 開頭嘅 key，所以請為你嘅 volume 揀其他名稱。

喺 Linux 上，path 會掛載為普通目錄，所以工具可以使用佢哋慣常嘅位置，
例如 `deps`, `_build` 同 `node_modules`。保持你正常嘅 `.gitignore` 規則。
喺 macOS 上，path 係 symlink：使用 `~/.npm` 等 download cache;
`node_modules` 以及會替換其 cache 目錄嘅工具
係唔支援嘅。喺 `.gitignore` 中忽略冇尾隨斜線嘅 workspace link.

## 儲存改動 {#saving-changes}

受管理嘅 cache 同自訂 volume 會儲存來自
你自己 repository 中任何 branch 嘅成功 job 變更：

| Provider | 儲存變更嘅 job |
| --- | --- |
| GitHub Actions | 來自儲存庫本身的推送、排程、手動調度、拉取請求與合併佇列作業 |
| Buildkite | Pipeline repository 嘅 webhook 同 schedule build，包括其 pull request |
| GitLab CI | 項目嘅 Push、排程同 Web pipeline，以及當連接擁有 <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci#merge-request-pipelines">API access token</.localized_link> 時，其自身 merge request 嘅 pipeline |

其他 job 可以使用快取，但佢哋嘅改動會被丟棄。呢啲包括
分支拉取請求、建構分支拉取請求的合併佇列作業，
`pull_request_target` 作業、從以下位置啟動的 Buildkite 建構：
API 或儀表板、來自分支的 GitLab 合併請求、合併列車
建構它的流水線、沒有 API 存取權杖的 GitLab 合併請求，以及 Buildkite 和 GitLab 標籤建構。在 GitHub Actions 上，屬於
tag push 嘅 job 會同 branch push 嘅 job 一樣儲存。冇改動 volume 嘅 job 會保留已儲存
版本。你可以喺 runner profile 縮減邊啲 branch 會儲存；請參閱
[選擇儲存嘅 branch](#choose-which-branches-save).

並行 job 會獨立運作；唔同 job 嘅改動唔會合併。
切勿快取憑證或無法取代嘅資料。

### 選擇儲存嘅 branch {#choose-which-branches-save}

你可以更改邊啲 branch 會儲存受管理快取同自訂 volume。開啟
**Runners → Profiles**, 編輯你 job 使用嘅 profile，然後展開 **儲存快取
從**. Job 會使用佢哋請求嘅 profile：喺 GitHub Actions 嘅 `runs-on:` 中，作為
Buildkite 嘅 queue，或者喺 GitLab CI 嘅 `tags:` 中。設定會套用到每個
由該 profile 上 job 使用嘅 volume，包括之後建立嘅 volume。

![Runner profile 表單展開咗「儲存快取來源」部分，開啟咗 Default branch，並加入咗 develop 同 release/* 作為額外 branch](/images/guides/features/runners/save-cache-from.png)

預設情況下，儲存庫入面每個成功嘅 job 都會儲存佢嘅改動。要只儲存
部分 branch 嘅改動，請開啟 **限制為特定 branch**:

- **預設 branch** 可讓每個儲存庫預設 branch 上嘅 job 儲存。將佢
  關閉以僅從額外 branch 儲存。
- 喺 **額外 branch**, 下方，加入最多 20 個同樣會儲存嘅 branch 名稱。使用
  `*` 作為萬用字元：`release/*` 會配對 `release/1.0`.

列喺 [儲存改動](#saving-changes) 中嘅 job 會喺
佢哋嘅 branch 配對時儲存改動。喺 GitHub Actions push 同 manual-dispatch 執行中，tag
名稱配對時亦會視為配對。

搭配 **限制為特定 branch** 時，GitHub Actions 合併佇列作業僅儲存
當額外分支命名該佇列時，如 `gh-readonly-queue/*` 所做；`*`
本身並不會包含它們。當任何排入佇列的拉取
請求來自分支，或當 Tuist 無法向 GitHub 確認
沒有任何請求來自分支。

其他 branch 上嘅 job 仍然可以使用快取，但佢哋嘅改動會
被丟棄。永遠唔會儲存嘅 job（例如 fork pull request）喺
配對嘅 branch 上亦唔會儲存。縮減呢啲設定或刪除 profile
丟棄佢哋唔再允許嘅待定變更；已刪除嘅設定檔會回退至
儲存來自每個分支嘅內容。

## 容量同保留期 {#capacity-and-retention}

Xcode 快取預設為 **30 GB**. 模組快取、Gradle 快取同
每個自訂磁區預設為 **20 GB**. 設定大小以調整快取或磁區嘅
其他容量，即 `1gb` 至 `100gb` 之間嘅整數 GB 值:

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

Gradle 快取同自訂磁區接受相同嘅 `size` 輸入
(GitLab CI 入面嘅 `TUIST_GRADLE_CACHE_SIZE` 同 `TUIST_VOLUME_SIZE`，同埋 `--size` 用於
`tuist-cache-volume`).
較大嘅大小會從下一個工作開始擴展磁區，同時保留其內容。較
小嘅大小則喺磁區下次被刪除或過期後生效。當工作要求
同一快取嘅唔同大小時，會套用最大嘅值，因此請喺
同一個地方聲明每個大小。

佢哋全部都會喺 **7 日內冇工作掛載後過期，**, 而下一個工作
喺過期後會以空磁區開始。Tuist 會修剪 Xcode 同模組
快取以符合其容量，而 Gradle 快取步驟會令 Gradle 移除
每個 job 首次 build 之後七日內未使用嘅條目。

自訂磁區唔會修剪舊依賴：請使用你工具嘅清理設定
嚟保持佢哋細小。寫入已滿磁區可能會導致工作失敗。當儲存嘅
內容達到 **80%** 嘅磁區容量，而工作喺其上耗盡空間時，
下一個工作會以空磁區開始，其變更會開始一個新嘅
儲存狀態。

## 檢查同刪除磁區 {#inspecting-and-clearing-volumes}

開啟 **執行器 → 磁區** 以檢查已用空間、快取命中率同工作歷史。
Xcode、模組同 Gradle 快取亦會顯示喺嗰度。

帳戶管理員可以揀選 **刪除磁區** 以移除磁區及其
儲存嘅內容。執行中嘅工作會保留佢哋嘅私人副本，但無法將佢哋儲存
返去，而下一個使用相同金鑰嘅工作會以空磁區開始。
已刪除嘅磁碟區唔會再顯示喺列表中。

要從終端機或工作流程刪除磁碟區，請查出佢嘅 ID 並將其傳入
`tuist runner volume delete`:

```bash
tuist runner volume list --account my-org --name gradle-build-cache --json
tuist runner volume delete <volume-id> --account my-org --yes
```

同樣嘅操作亦可透過
[API](https://tuist.dev/api/docs#tag/runners) 以 `DELETE /api/accounts/{account_handle}/runners/volumes/{volume_id}` 呼叫
以及透過 [MCP 伺服器](/guides/features/agentic-coding/mcp) 以
`delete_runner_volume`。所有方法都需要帳戶管理權限或
具備 `account:runners:write` 權限範圍嘅 token。
