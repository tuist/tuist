---
title: 進階 Elixir 快取設定
titleTemplate: ":title · 快取 · 指南 · Tuist"
description: 設定額外編譯輸入、依賴項選擇及可移植重用。
---

# 進階 Elixir 快取設定

請先參考 <.localized_link href="/guides/features/cache/elixir">Elixir 快取設定指南</.localized_link>.
以下選項僅在專案有額外編譯
輸入、依賴項例外或不同簽出路徑時才需要。

## 選擇依賴項

`cache: true` 會自動快取支援的依賴項。關鍵字清單具有
相同的自動選擇功能，並可選擇性覆寫：

```elixir
cache: [exclude: [:a_dependency_with_compile_time_side_effects]]
```

若要改為將快取限制在特定依賴項：

```elixir
cache: [dependencies: [:nimble_options, :nimble_parsec]]
```

`dependencies: :all` 明確選擇所有支援的依賴項；
`dependencies: []` 則不選擇任何項目。 `exclude:` 優先於上述兩種選擇。
省略 `cache`，或將其設定為 `false` 或 `nil`，會停用快取。

支援的依賴項透過 Hex 或 Git 擷取，並使用標準 Mix
編譯器管道處理 Elixir/Erlang 原始碼，或使用 rebar3 一般純 BEAM
編譯。當上游
依賴項使用 rebar3 時，Mix 依賴項亦可重用產物。Rebar 設定、原始碼/標頭檔及 rebar3
可執行檔指紋會參與鍵值計算。封裝的 `ebin/*.app` 中繼資料及
被動 Makefile 亦受支援。Rebar 設定指令碼在查詢前已由 Mix
評估完畢；其原始碼及有效設定
會納入鍵值。應用程式原始碼指令碼（`*.app.src.script`）會稍後由
rebar3 評估，並需要經審核的建構器合約，建構外掛程式及
編譯掛鉤亦同。缺少的 rebar3 啟動器會在指紋擷取前安裝，
使用 Mix 的一般安裝程式；冷啟動工作器仍需存取該安裝程式。

自訂追蹤器、原始碼符號連結、umbrella 根目錄及包含本機
依賴項的鏈結皆能正常編譯。Tuist 自身的引導依賴項在冷啟動工作器上亦能
正常編譯。結構上的合格條件並不能證明任意
編譯程式碼是封閉的。

## 宣告額外輸入

原始碼樹、鎖定的依賴項識別碼、上游來源、BEAM 及資源、
依賴項執行階段/選擇性/應用程式旗標、已解析的應用程式中繼資料、
明確的有效應用程式設定、編譯器選項（包括詞彙分析器
及剖析器選項）、Mix 環境
及目標，以及工具鏈識別碼皆會自動納入。依賴項特定
`env:` 同 `system_env:` 輸入 key，然後喺該環境下評估設定
環境。應用程式預設值透過原始碼輸入進入，而唔係 VM 載入狀態。

對於讀取原始碼樹外檔案或額外
編譯時環境變數嘅依賴項，請宣告呢啲輸入：

```elixir
cache: [
  inputs: ["schemas", "config/compiler-input.json"],
  env: ["YOUR_COMPILER_OPTION"]
]
```

Elixir 巨集同模組主體可以讀取任意檔案、環境、周圍
程式碼路徑、網絡回應同時間。Tuist 唔會自動發現
呢啲讀取。更改未宣告嘅輸入可能會產生過時嘅輸出。排除
具有依賴時間或網絡編譯，或必須
喺每次建構時執行嘅副作用嘅依賴項；使用 `dependencies:` 用於經過審計嘅依賴項允許清單
當你需要更嚴格嘅控制時。

標準編譯器/執行時期變數（`ERL_COMPILER_OPTIONS`, `ELIXIR_ERL_OPTIONS`,
`ERL_AFLAGS`, `ERL_FLAGS`, `ERL_ZFLAGS`, `SOURCE_DATE_EPOCH`, `ERL_LIBS`, `MIX_PATH`
同 `MIX_ARCHIVES`）會自動擷取。工具鏈身分包括
Elixir 建構版本、完整 OTP 版本（如有）、ERTS、編譯器 bytecode、OS/版本、
架構、字組大小同位元組順序。有效內容會喺
每次查詢前擷取。每個依賴項嘅輸入模型可能會喺
一次準備中共享以進行查詢規劃；編譯會清除規劃，而還原會使
已安裝應用程式嘅記錄失效。分段安裝同發佈總會檢查
新輸入，而唔係重用查詢規劃。查詢未命中亦會喺編譯前擷取新
key。更改嘅輸入會拒絕分段命中，而唔係安裝
為較早輸入建構嘅程式碼。

Key 使用確定性 term 編碼同排序嘅檔案系統遍歷。無序
builder 宣告同已宣告嘅輸入集會被排序同去重；有序
編譯器選項保留其順序。檔案內容、名稱、可執行位元同
缺失路徑很重要，檔案系統時間戳則唔重要。檔案宣告唔會建模
擁有權、時間戳或其他檔案系統中繼資料；排除從呢啲值推導
輸出嘅 builder。上游編譯器 manifest 會
被排除作為增量簿記；故意讀取佢哋內容嘅程式碼
必須將佢哋宣告為額外輸入。Regex 設定使用其來源同
選項，永遠唔會使用 VM 本機編譯參考。其他不透明嘅執行時期值會繞過
快取。更新嘅 key 模型會使較舊嘅條目失效，而唔需要遷移。

確定性 key 編碼同確定性編譯器輸出係分開嘅。如果
上游 BEAM 中繼資料喺近期
Elixir 版本之間嘅其他相同建構中發生變化，請考慮設定 `ERL_COMPILER_OPTIONS='[deterministic]'` 喺
SDK 啟動、播種同快取消耗之前。將佢同任何現有編譯器
選項合併，並喺更改設定時重新建構依賴項輸出一次。SDK
唔會自動設定佢；其準確值仍然係 key 嘅一部分。完成
上游 bytes 仍然係經 hash 處理，並冇被標準化或移除。呢個並唔係
跨 checkout 或任意 builder 嘅可重現性保證。編譯器選項
亦會省略來源同選項， `module_info(:compile)`，所以請喺採用前驗證覆蓋率、
除錯同來源探索工具。編譯器旗標並唔會
修正編譯時產生器嘅排序問題。SDK 需要 Mint 1.12.0 或以上版本，
以套用安全性修正。Mint 1.10 或以上版本會對用於產生 HTTP/2 框架函數嘅 map 進行排序；請更新較舊
Mint lock 條目。其他依賴項同編譯器 pass
仍然可能會產生唔同嘅 bootstrap BEAM，即使啟用咗 `deterministic` 。

Lexer 同 parser 嘅輸出只係喺佢哋唔存在於
鎖定嘅 Git tree 或 Hex package 檔案清單時，先會被視為衍生檔案。已附帶嘅 `.erl` 檔案同
不透明目錄/submodule 內容仍然係普通輸入；重新生成嘅已附帶
檔案必須通過相同嘅 post-staging 輸入校驗。生成器模板
來自 OTP 嘅 `parsetools` 亦會納入 toolchain 身份。請保持依賴項來源
checkout 喺並行構建之間隔離：生成器同 native builder 可能會
寫入 `deps/`。巢狀/自訂 rebar 生成器佈局可能仍然需要
已審計 `generated` 宣告。

## Native 同自訂 builder

對於已審計嘅 Mix、rebar3 或 Make builder，請宣告每個依賴項嘅合約：

```elixir
cache: [
  builders: [
    bcrypt_elixir: [
      platform: "build-image@sha256:YOUR_IMMUTABLE_IMAGE_DIGEST",
      outputs: ["priv/bcrypt_nif.so"],
      tools: ["cc", "make"],
      env: ["YOUR_BUILDER_OPTION"]
    ]
  ]
]
```

`platform` 識別相容嘅 native 構建環境。請使用不可變嘅
image/toolchain 身份，涵蓋編譯器、SDK、系統標頭檔同共享
函式庫，而唔係可重用嘅標籤例如 `linux`。Elixir/OTP 同一般嘅
平台檢查仍然適用。呢個係對 builder 嘅明確審計，而唔係
自動發現 native 輸入或所需嘅副作用。無效嘅明確
builder 合約會引發可跟進嘅設定錯誤，而唔係默默地
令快取保持停用。

`outputs` 列出相對於依賴項應用程式構建
目錄嘅所需路徑。列出運行時實際需要嘅函式庫/可執行檔。缺少
輸出會觸發恢復或編譯，即使 Mix 認為 BEAM
係最新；唔完整嘅快照會被拒絕。宣告額外嘅環境
變數，使用 builder 嘅 `env` 同外部檔案/目錄，使用其
`inputs`，相對於使用端專案。Native keys 自動包括
標準構建環境變數，例如 `PATH`, `CC`, `CXX`, `CFLAGS`,
`LDFLAGS`, `SDKROOT` 同 `RUSTFLAGS`，使用依賴嘅有效 `system_env`
覆寫。已解析嘅 Mix 專案設定亦會加入建構器鍵。
依賴自身定義嘅函數 `mix.exs`，例如捕獲嘅 compile
別名，會按名稱進入，因為該檔案嘅位元組已經係輸入；其他
函數值設定無法快取。

選擇性 `tools` 名稱會喺該有效 `PATH`；相對工具路徑
相對於依賴原始碼目錄。可執行檔位元組同已解析嘅
路徑會進入鍵，而無法使用嘅已宣告工具會繞過快取。啟動器或
編譯器包裝器指紋並唔涵蓋其 SDK、子程序或系統
函式庫：不可變嘅 `platform` 同額外嘅 `inputs` 必須涵蓋呢啲。
`MAKEFLAGS` 會逐字保留，因為自訂建構器可以讀取佢。繼承嘅
GNU make jobserver 識別碼因此可能導致喺
執行之間出現安全嘅快取未命中；喺隔離嘅快取作業中使用穩定嘅建置旗標，而唔好假設呢啲
值會從鍵中移除。

有啲建構器會喺 `deps/` 之下產生檔案，而唔係只有 `_build/`。喺
中列出相對於該依賴原始碼目錄嘅 `generated`路徑，例如
`generated: ["priv/native"]`。只有呢啲產生嘅路徑會從原始碼
輸入中排除。唔好排除原始資源或原始碼檔案：佢哋必須保留為
輸入。路徑係字面值，唔包含萬用字元或遍歷。合約、平台、
額外輸入、環境值同任何自訂依賴編譯命令
全部都會參與鍵嘅生成。 `compile: false` 仍然係選擇退出編譯；
呢類依賴既唔會快取亦唔會報告。

已審核嘅快照會將來源支援嘅 `ebin`, `priv`, `include` 同 `src`
資源實體化到還原嘅應用程式中。原生函式庫、port 可執行檔、
標頭同產生嘅資源因此可以喺冷簽出中保留，而唔會
修改其依賴來源。可執行檔模式同包含嘅相對
資源符號連結會保留；逃逸、絕對同循環連結會被拒絕。
所有上游應用程式資源都會進入下游鍵，包括普通
`priv` 資源同自訂輸出目錄，唔止係原生函式庫或 BEAM。
直接讀取生產者原始碼路徑嘅程式碼唔會被搬移；帶有
應用程式產物以外嘅強制副作用仍然需要呢啲步驟。

### 非原生建構器

有啲自訂編譯步驟唔會運行原生工具鏈：例如複製檔案嘅別名
套件已經附帶、運行 `mix format` 格式化後嘅原始碼或建立一個
空目錄、應用程式原始碼腳本、或者只係加入一個
文件提供者嘅 rebar3 插件，又或者係根據
套件入面嘅校驗碼檔案驗證過嘅預編譯 NIF 下載。用 `native: false` 代替
`platform`:

```elixir
cache: [
  builders: [
    phoenix: [native: false, outputs: []],
    lumis: [
      native: false,
      outputs: ["priv/native"],
      generated: ["priv/native"],
      env: ["LUMIS_BUILD", "LUMIS_USE_LEGACY_ARTIFACTS", "TARGET_ARCH", "TARGET_OS"]
    ]
  ]
]
```

呢啲鍵會略過 `PATH` 同其他原生建構變數，所以機器
即使使用唔同嘅映像同工具鏈位置都可以共用產物。 `tools` 同
`platform` 唔被接受。其他規則依然適用：原始碼、
依賴項目已解析嘅設定同編譯別名、Elixir/OTP 同
作業系統系列都會保留喺鍵入面，而 `outputs`, `generated`, `env` 同
`inputs` 嘅意思同上。宣告步驟讀取嘅每個變數，例如
揀選預編譯 NIF 變體或強制進行原始碼建構嘅變數。
寫入 `deps/` 嘅步驟必須喺 `generated`列出呢啲路徑。已變更嘅
原始碼喺編譯後仍然會被捕捉。使用 `native: false` 只係用於
輸出唔依賴原生工具鏈嘅步驟；當編譯器運行時，使用
`platform` 合約。

喺自訂建構器嘅輸入同輸出經過審查之前，保持將佢哋排除。一個
合約唔會移除冷啟動 SDK 引導編譯、64 MiB 嘅產物
限制，或者對相容建構環境嘅需求。

## 跨 checkout 路徑重用

預設情況下，checkout 路徑會參與鍵嘅計算。如果你嘅依賴項目唔依賴
生產者路徑，可以啟用唔同 checkout 位置之間嘅重用：

```elixir
cache: [portable: true]
```

嵌入 checkout 路徑嘅設定值，例如根據
`__DIR__` 喺 `config/config.exs`入面建立嘅路徑，唔會改變可移植鍵。同樣，
你嘅 Elixir 工具鏈安裝喺邊度：archive 同 rebar3 係根據內容嚟計算。
建構器鍵會略過 `PATH`，名稱宣告 `tools` 係根據名稱同位元組而唔係
而係根據搵到嘅位置，並替換另一個入面嘅 checkout 路徑
native build 變數。使用相同工具喺
相同 `platform` 嘅原生依賴，因此喺另一部機器上保留其 key。佢嘅下游
依賴喺原生輸出位元組完全相同時亦會共享 key，而
記錄絕對路徑嘅編譯器 debug 資訊會阻止此情況。

快取嘅 BEAM 會保留產生者嘅 debug/source 路徑同編譯時 `__DIR__`,
`__ENV__.file` 同 `File.cwd!()` 值。可攜式重用唔會重寫呢啲值。
資源連結指向目前嘅 source checkout。上游 BEAM 位元組亦會
計入 keys 並可能嵌入路徑，因此重用可能需要從同一快取還原上游
閉包，而唔係獨立重新編譯。

## 儲存與存取

| 選項 | 預設值 | 用途 |
| --- | --- | --- |
| `remote` | `true` | 本地快取未命中時使用共享遠端快取 |
| `upload` | `true` | 遠端發佈新 bundle `false` 仍允許讀取與本地快照 |
| `path` | Tuist 嘅快取目錄，位於 `mix/dependencies/v1` | 選擇其他本地 store |
| `endpoint` | 自動探索 | 覆寫帳戶嘅 HTTPS REAPI endpoint |

`upload: false` 控制客戶端行為，而非授權。專案快取
權限由伺服器強制執行。只能讀取
專案快取嘅憑證會自動跳過上傳。專案 `endpoint:` 選項與探索到嘅
endpoint 需要 HTTPS，loopback 除外（`localhost`, `127.0.0.1`, `::1`)
開發 endpoint

非空嘅 `TUIST_CACHE_ENDPOINT` 會覆寫 `endpoint:` 與探索。託管
runner 會用它來存取其私有叢集內快取。此由營運者控制嘅
環境覆寫亦允許喺非 loopback 主機上使用 HTTP。HTTP 會傳送
專案範圍嘅快取 token 與產物且未加密，因此僅喺受信任嘅
網絡上使用。無效嘅覆寫會回退至本地快照而唔會嘗試探索。

本地快照與遠端 bundle 限制為 64 MiB；較大嘅
產物會進行編譯而唔會被快取。本地 store 冇自動淘汰機制；
請視需要移除其內容。遠端產物使用 Kura 現有嘅保留、
淘汰與專案清理規則。

> [!IMPORTANT]
> 編譯器 manifest 同 BEAM 可能會嵌入生產者路徑同編譯時嘅值，
> 包括機密資訊。Project cache 讀取器可以存取呢啲產物。Cache
> 寫入器係受信任嘅程式碼生產者：digest 檢查可以偵測損壞，而唔係
> 惡意可執行 BEAM。唔好將 cache 寫入憑證暴露畀唔受信任嘅
> PR 作業，或者喺有呢啲憑證可用嘅情況下編譯唔受信任嘅依賴項。

## 排查快取未命中問題

- 執行 `mix tuist.setup` 安裝套件後執行，並提交產生嘅
  Mix 設定。Setup 會保留其他別名同 Tuist 選項；佢會拒絕
  自訂編譯動作，而唔係靜默移除佢哋。
- 保留產生嘅編譯別名。直接 `mix tuist.compile` 工作
  探索可能會喺快取檢查之前編譯依賴項。
- 已選取且受支援依賴項嘅最新有效輸出會計為
  原因為 `up_to_date`嘅本地快取命中。佢哋唔會追溯發佈，而且
  唔會帶有產物金鑰、傳輸位元組、還原延遲或預計節省時間。要測試
  快照還原，請使用
  `mix deps.clean NAME --build` 喺快取填滿後清理受支援依賴項嘅編譯，然後再次編譯。
- 因為目前嘅輸出唔會發佈，所以保留 `_build`
  喺執行之間嘅 CI 作業只會上傳佢重新編譯嘅依賴項。要為其他
  機器提供所有項目嘅快取命中，請從空白嘅 `_build` 開始編譯，並確保喺佢哋使用嘅每個
  環境中具備寫入 `MIX_ENV` 權限。
- 設定 `TUIST_DEBUG=1` 以印出每個依賴項嘅結果（`local_hit`,
  `remote_hit`, `miss` 或 `bypass` 及其原因）同產物金鑰。呢個功能
  即使無法提交建置報告（例如使用唯讀
  快取 token）仍然有效。比較機器之間嘅金鑰以搵出唔同嘅輸入。
- 比對 `MIX_ENV`, `MIX_TARGET`、編譯器設定同宣告嘅輸入。路徑變更
  亦會變更金鑰，除非啟用可攜式重用。
- 唔受支援嘅依賴項會顯示為 **未快取**, ，而唔係快取未命中。佢哋會被排除
  喺命中率之外。既冇查找亦冇最新本地快取命中嘅建置會有
  無法使用率，而唔係 0%。
- 缺少憑證、無法使用嘅端點或損毀嘅快照會退回至
  編譯。編譯器失敗仍然會導致建構失敗。
- CAS 記錄可能會在建構報告之後到達。重新整理以查看新匯入嘅
  傳輸。本機快取命中同舊版建構冇遠端 CAS 輸出。

伺服器需要支援編譯報告合約 `0.2` 以記錄 `up_to_date`
本機快取命中。如果較舊嘅伺服器明確拒絕快取資料或結構描述
列舉值，套件會重試報告一次，並唔包含呢啲新嘅重用
觀察。編譯詳細資訊同其他快取結果會被保留；
新嘅本機重用仍然唔可用，直到伺服器升級。部署
伺服器優先可以避免呢個額外請求。合約版本唔會協商
支援，而且驗證失敗、傳輸失敗同其他驗證
訊息唔會重試。列舉錯誤唔會喺較舊嘅
伺服器上識別其欄位；保留嘅無效欄位仍然會喺單次重試時失敗。

## 手動編譯整合

如果 setup 無法安全咁編輯你專案嘅設定，請手動將呢個別名同
呢啲函數加入到你嘅 Mix 專案模組入面，保留任何自訂
編譯動作：

```elixir
# In aliases/0:
compile: &compile/1

# In the same Mix project module:
defp compile(args) do
  if "--no-compile" not in args do
    compile_tuist_ex()
  end

  Mix.Task.run("deps.loadpaths", ["--no-compile", "--no-deps-check"])
  Mix.Task.run("tuist.compile", args)
end

defp compile_tuist_ex do
  deps =
    ["tuist_ex"]
    |> Mix.Dep.filter_by_name(Mix.Dep.load_and_cache(), include_children: true)
    |> Enum.reject(&(Mix.Dep.ok?(&1) and &1.scm.fetchable?()))
    |> Enum.map(&Atom.to_string(&1.app))

  if deps != [], do: Mix.Task.run("deps.compile", deps)
end
```

呢啲函數會喺其他依賴項之前編譯並載入 Tuist，包括喺
冷平行建構上，並喺 Tuist 同其依賴項
已經編譯或命令使用 `--no-compile`執行時跳過呢啲工作。同樣嘅函數
適用於 Hex、Git 同路徑安裝；唔需要腳本路徑。

如果你嘅別名以 `deps.compile tuist_ex --include-children`開頭，每次
`mix compile` 都會重建 Tuist 嘅依賴項，並可能重新編譯你成個
專案。執行 `mix tuist.setup` 再次嚟替換佢。

## 運作方式

Elixir 快取使用共用嘅 REAPI ActionCache/CAS 管線、驗證同
Bazel 使用嘅 Kura 簽名分析，而唔係獨立嘅 Mix 儲存服務。建模嘅
輸入鍵引用包含完整編譯套件原始位元組 SHA-256 摘要嘅 ActionResult。
Tuist 會驗證其檔案、應用程式中繼資料、
宣告嘅 BEAM 同 SCM 清單，然後進行分段安裝。損毀嘅項目會喺
成功編譯後修復。

喺 OTP 28 或之後版本，遠端工作階段會協商 zstd 壓縮以用於 ByteStream
至少 1 KiB 嘅傳輸。唔可壓縮嘅上傳、較舊嘅 OTP 執行環境同伺服器
如果冇壓縮會使用 identity 傳輸。摘要、產物限制同報告嘅
位元組係指未壓縮嘅內容。解碼嘅位元組喺安裝前會受到限制並驗證。
安裝。每個依賴項仍然係單一嘅 CAS 套件，避免逐個檔案或
將細小構件嘅請求分塊。

遠端憑證/連接會延遲解析；閒置構建同本地快取命中
（包括已經係最新嘅輸出）唔會聯絡遠端端點。每次結束時都會關閉一個工作階段，包括
編譯器失敗。客戶端 RPC 有 30 秒嘅期限。Mix 仍然負責
鎖定檢查、本地依賴編譯同唔支援嘅工作。

Dashboard 延遲/字節數保留本地與遠端來源嘅區分，並區分
無法使用嘅值同測量為零嘅情況。遠端計時測量客戶端 CAS 傳輸，
而本地計時包括驗證同安裝；兩者都唔包括
編譯。CAS 輸出使用成功嘅 Kura 簽名傳輸，而唔係本地副本
或動作輸入鍵。吞吐量係字節數除以測量時間；壓縮後
大小無法使用。估計避免嘅編譯時間係生產者嘅
原始編譯時間，而唔係測量嘅端到端構建節省時間。

獨立且就緒嘅依賴項會以最多四個並發
請求喺同一個 HTTP/2 連接上獲取。這將解碼後嘅 bundle 緩衝限制為
四個構件，每個都受 64 MiB 限制。鍵規劃、Mix 狀態同
安裝仍然保持序列化。下游鍵等待上游構件；
預取嘅字節數只喺其準確嘅輸入鍵下被消耗，輸入
喺遠端安裝前會重新檢查。已經係最新嘅輸出同本地快照
唔會引發推測性遠端請求。編譯同上傳仍然保持串行
針對選定嘅快取未命中；並發唔係保證每次構建都會更快嘅承諾。

## 每個依賴都可以跳過編譯嗎？

兼容嘅快取命中可以跳過受支援依賴嘅編譯，但 `cache: true`
係故障開放嘅，並唔係零編譯保證。缺失/被驅逐嘅條目、
唔支援嘅構建器同冷啟動 SDK 仍然可以編譯。高命中率
本身並唔能確立實際時間嘅加速。

對於構建一次/測試多次嘅 CI，請使用
<.localized_link href="/guides/features/test-sharding/elixir">Elixir 測試分片</.localized_link>
嚟分發準確準備好嘅構建，而唔係期望每個 worker 都
從每個依賴嘅快取命中重建佢。重用完整構建，特別係
包含原生庫嘅構建，仍然需要兼容嘅平台、工具鏈
同配置。任意自訂構建唔可以安全咁跳過佢哋嘅構建步驟
而唔對佢哋嘅外部輸入、輸出同所需嘅副作用進行建模。
