---
{
  "title": "遙測",
  "titleTemplate": ":title | 自架 | Server | 指南 | Tuist",
  "description": "透過 Prometheus 指標、OpenTelemetry 追蹤與日誌轉發，監控你的 Tuist 伺服器。"
}
---
# 遙測 {#telemetry}

Tuist 提供三種互補的可觀測性訊號： **指標** (Prometheus)、 **追蹤** (OpenTelemetry) 以及 **日誌** (相容 Loki)。這三者皆為選用，可獨立啟用。

## 分散式追蹤 (OpenTelemetry) {#opentelemetry}

Tuist 支援 [OpenTelemetry](https://opentelemetry.io/) 以進行分散式追蹤。啟用後，伺服器會發出 HTTP 請求 (Phoenix 和 Bandit)、資料庫查詢 (Ecto)、傳出 HTTP 呼叫 (Finch) 以及 Broadway 訊息處理的追蹤。這些追蹤能讓你瞭解請求延遲、找出緩慢的查詢，並跨服務追蹤請求。

### 設定 {#opentelemetry-configuration}

設定以下環境變數以啟用追蹤匯出：

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | OpenTelemetry Collector 的 gRPC 端點 (例如 Grafana Alloy、Jaeger 或任何相容 OTLP 的 collector) | 否 | | `http://localhost:4317` |

若未設定此變數，則會停用追蹤且不會增加任何額外負擔。

### 已插樁的函式庫 {#opentelemetry-instrumented-libraries}

啟用追蹤時，會自動對以下函式庫進行插樁：

- **Bandit** -- HTTP 伺服器連線 span
- **Phoenix** -- 請求生命週期 span (控制器動作、LiveView)
- **Ecto** -- 包含查詢中繼資料的資料庫查詢 span
- **Finch** -- 傳出 HTTP 用戶端請求 span
- **Broadway** -- 訊息處理管線 span

### 使用 Grafana Alloy 的設定範例 {#opentelemetry-alloy-example}

若你使用 [Grafana Alloy](https://grafana.com/docs/alloy/latest/) 作為你的 collector，請將其設定為接收 OTLP 追蹤並轉發至你的追蹤後端 (例如 Grafana Cloud Tempo)：

```alloy
otelcol.receiver.otlp "default" {
  grpc {
    endpoint = "0.0.0.0:4317"
  }
  output {
    traces = [otelcol.exporter.otlp.your_backend.input]
  }
}
```

接著將 `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` 設定為指向 Alloy 執行個體，例如 `http://alloy:4317`.

## 日誌轉發 (Loki) {#log-forwarding}

Tuist 可以將應用程式日誌轉發至 [Loki](https://grafana.com/oss/loki/)-相容的端點。這讓你可以將日誌與指標和追蹤資料集中管理，以獲得完整的可觀測性視圖。日誌透過 Loki HTTP push API (`/loki/api/v1/push`) 推送，並包含 `app` 的標籤, `env` 和 `level`.

### 設定 {#log-forwarding-configuration}

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_LOKI_URL` | Loki 相容 push API 端點的基礎 URL | 否 | | `http://localhost:3100` |

若未設定此變數，則會停用日誌轉發。

### 使用 Grafana Alloy 的設定範例 {#log-forwarding-alloy-example}

Grafana Alloy 可以使用其 [`loki.source.api`](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.source.api/) 元件：

```alloy
loki.source.api "default" {
  http {
    listen_address = "0.0.0.0"
    listen_port    = 3100
  }
  forward_to             = [loki.write.your_backend.receiver]
  use_incoming_timestamp = true
}

loki.write "your_backend" {
  endpoint {
    url = "https://your-loki-instance/loki/api/v1/push"
    basic_auth {
      username = "your-username"
      password = "your-password"
    }
  }
}
```

然後設定 `TUIST_LOKI_URL=http://alloy:3100`.

如果 Loki 執行個體公開了 push API，你也可以直接將 `TUIST_LOKI_URL` 指向該執行個體。

## Prometheus 指標 {#prometheus-metrics}

你可以使用 [Prometheus](https://prometheus.io/) 和視覺化工具（例如 [Grafana](https://grafana.com/) ）來建立符合你需求的自訂儀表板。Prometheus 指標透過 9091 連接埠上的 `/metrics` 端點提供。Prometheus 的 [scrape_interval](https://prometheus.io/docs/introduction/first_steps/#configuring-prometheus) 應設定為小於 10_000 秒（我們建議 30 秒，以平衡可觀測性與指標擷取成本）。

## 真實使用者監控 {#real-user-monitoring}

Tuist 可以使用 [Grafana Faro](https://grafana.com/oss/faro/) Web SDK（內建於提供的 JavaScript 中）來回報行銷網站、文件和儀表板的瀏覽器效能。它會擷取 Core Web Vitals（包括 Largest Contentful Paint）、未攔截的錯誤和頁面瀏覽量，並將它們傳送至 [Faro 接收器](https://grafana.com/docs/alloy/latest/reference/components/faro/faro.receiver/) （由你自行執行，例如 Grafana Alloy 中的 `faro.receiver` 元件，它會轉發至 Loki 和 Tempo）。

### 設定 {#real-user-monitoring-configuration}

| 環境變數 | 說明 | 必填 | 預設值 | 範例 |
| --- | --- | --- | --- | --- |
| `TUIST_FARO_COLLECTOR_URL` | 瀏覽器傳送 Faro 負載的 URL | 否 | | `/-/faro` |

> [!NOTE]
> 只有在設定 `TUIST_FARO_COLLECTOR_URL` 時才會啟用真實使用者監控。若未設定，則不會收集任何瀏覽器遙測資料，也不會載入任何第三方指令碼。

使用同源路徑（例如 `/-/faro`）可避免跨來源請求，並保持瀏覽器的內容安全原則不變。請透過您的 Ingress 將其指向您的 Faro 接收器。

### 收集的資料 {#real-user-monitoring-collected}

- **網頁核心指標**: LCP、CLS、INP、FCP 和 TTFB，由瀏覽器自動擷取
- **頁面瀏覽**: 在載入及 Phoenix LiveView 導覽時記錄
- **視圖**: 每個有效負載都會攜帶產生它的區段 — `marketing`, `docs`, `dashboard` 或 `api-docs`
- **錯誤**: 未攔截的例外狀況及未處理的 Promise 拒絕

### 隱私權考量 {#real-user-monitoring-privacy}

- 不會附加使用者身分：有效負載不包含使用者 ID、電子郵件或帳戶資訊
- 工作階段不會跨訪客留存，因此不會將任何資料寫入瀏覽器儲存空間
- 主控台擷取已關閉，因此應用程式日誌輸出永遠不會從瀏覽器傳送出去

## Elixir 指標 {#elixir-metrics}

預設情況下，我們會包含 Elixir 執行環境、BEAM、Elixir 以及我們使用的部分程式庫的指標。以下是您可以預期看到的一些指標：

- [應用程式](https://hexdocs.pm/prom_ex/PromEx.Plugins.Application.html)
- [BEAM](https://hexdocs.pm/prom_ex/PromEx.Plugins.Beam.html)
- [Phoenix](https://hexdocs.pm/prom_ex/PromEx.Plugins.Phoenix.html)
- [Phoenix LiveView](https://hexdocs.pm/prom_ex/PromEx.Plugins.PhoenixLiveView.html)
- [Ecto](https://hexdocs.pm/prom_ex/PromEx.Plugins.Ecto.html)
- [Oban](https://hexdocs.pm/prom_ex/PromEx.Plugins.Oban.html)

我們建議您查閱這些頁面，以了解有哪些可用的指標及其使用方法。

## 執行指標 {#runs-metrics}

一組與 Tuist 執行相關的指標。

### `tuist_runs_total` (計數器) {#tuist_runs_total-counter}

Tuist 執行的總次數。

#### 標籤 {#tuist-runs-total-tags}

| 標籤 | 說明 |
|--- | ---- |
| `name` | 所執行的 `tuist` 指令名稱，例如 `build`, `test` 等。 |
| `is_ci` | 布林值，指示執行器是 CI 還是開發者機器。 |
| `status` | `success` 時為 `0`, `failure` 時為 `1`. |

### `tuist_runs_duration_milliseconds` (直方圖) {#tuist_runs_duration_milliseconds-histogram}

每次 tuist 執行的總時間（毫秒）。

#### 標籤 {#tuist-runs-duration-miliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `name` | 所執行的 `tuist` 指令名稱，例如 `build`, `test` 等。 |
| `is_ci` | 布林值，指示執行器是 CI 還是開發者機器。 |
| `status` | `success` 時為 `0`, `failure` 時為 `1`. |

## 快取指標 {#cache-metrics}

與 Tuist 快取相關的一組指標。

### `tuist_cache_events_total` (計數器) {#tuist_cache_events_total-counter}

二進位快取事件總數。

#### 標籤 {#tuist-cache-events-total-tags}

| 標籤 | 說明 |
|--- | ---- |
| `event_type` | 可為 `local_hit`、, `remote_hit` 或 `miss`. |

### `tuist_cache_uploads_total` (計數器) {#tuist_cache_uploads_total-counter}

上傳至二進位快取的次數。

### `tuist_cache_uploaded_bytes` (總和) {#tuist_cache_uploaded_bytes-sum}

上傳至二進位快取的位元組數。

### `tuist_cache_downloads_total` (計數器) {#tuist_cache_downloads_total-counter}

從二進位快取下載的次數。

### `tuist_cache_downloaded_bytes` (總和) {#tuist_cache_downloaded_bytes-sum}

從二進位快取下載的位元組數。

---

## 預覽指標 {#previews-metrics}

與預覽功能相關的一組指標。

### `tuist_previews_uploads_total` (總和) {#tuist_previews_uploads_total-counter}

上傳的預覽總數。

### `tuist_previews_downloads_total` (總和) {#tuist_previews_downloads_total-counter}

下載的預覽總數。

---

## 儲存指標 {#storage-metrics}

與產物儲存至遠端儲存空間（如 S3）相關的一組指標。

> [!TIP]
> 這些指標有助於瞭解儲存作業的效能並找出潛在的瓶頸。


### `tuist_storage_get_object_size_size_bytes` (直方圖) {#tuist_storage_get_object_size_size_bytes-histogram}

從遠端儲存空間擷取之物件的大小（位元組）。

#### 標籤 {#tuist-storage-get-object-size-size-bytes-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |


### `tuist_storage_get_object_size_duration_miliseconds` (histogram) {#tuist_storage_get_object_size_duration_miliseconds-histogram}

從遠端儲存空間取得物件大小的時間長度（以毫秒為單位）。

#### 標籤 {#tuist-storage-get-object-size-duration-miliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |


### `tuist_storage_get_object_size_count` (counter) {#tuist_storage_get_object_size_count-counter}

從遠端儲存空間取得物件大小的次數。

#### 標籤 {#tuist-storage-get-object-size-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |

### `tuist_storage_delete_all_objects_duration_milliseconds` (histogram) {#tuist_storage_delete_all_objects_duration_milliseconds-histogram}

從遠端儲存空間刪除所有物件的時間長度（以毫秒為單位）。

#### 標籤 {#tuist-storage-delete-all-objects-duration-milliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `project_slug` | 正在刪除其物件的專案代稱。 |


### `tuist_storage_delete_all_objects_count` (counter) {#tuist_storage_delete_all_objects_count-counter}

從遠端儲存空間刪除所有專案物件的次數。

#### 標籤 {#tuist-storage-delete-all-objects-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `project_slug` | 正在刪除其物件的專案代稱。 |


### `tuist_storage_multipart_start_upload_duration_milliseconds` (histogram) {#tuist_storage_multipart_start_upload_duration_milliseconds-histogram}

開始上傳至遠端儲存空間的時間長度（以毫秒為單位）。

#### 標籤 {#tuist-storage-multipart-start-upload-duration-milliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |

### `tuist_storage_multipart_start_upload_duration_count` (counter) {#tuist_storage_multipart_start_upload_duration_count-counter}

開始上傳至遠端儲存空間的次數。

#### 標籤 {#tuist-storage-multipart-start-upload-duration-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |


### `tuist_storage_get_object_as_string_duration_milliseconds` (histogram) {#tuist_storage_get_object_as_string_duration_milliseconds-histogram}

從遠端儲存空間以字串形式取得物件的時間長度（以毫秒為單位）。

#### 標籤 {#tuist-storage-get-object-as-string-duration-milliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |

### `tuist_storage_get_object_as_string_count` (計數) {#tuist_storage_get_object_as_string_count-count}

從遠端儲存中以字串形式提取物件的次數。

#### 標籤 {#tuist-storage-get-object-as-string-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |


### `tuist_storage_check_object_existence_duration_milliseconds` (直方圖) {#tuist_storage_check_object_existence_duration_milliseconds-histogram}

檢查遠端儲存中物件是否存在的時間長度 (以毫秒為單位)。

#### 標籤 {#tuist-storage-check-object-existence-duration-milliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |

### `tuist_storage_check_object_existence_count` (計數) {#tuist_storage_check_object_existence_count-count}

檢查遠端儲存中物件是否存在的次數。

#### 標籤 {#tuist-storage-check-object-existence-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |

### `tuist_storage_generate_download_presigned_url_duration_milliseconds` (直方圖) {#tuist_storage_generate_download_presigned_url_duration_milliseconds-histogram}

為遠端儲存中的物件產生下載預簽名 URL 的時間長度 (以毫秒為單位)。

#### 標籤 {#tuist-storage-generate-download-presigned-url-duration-milliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |


### `tuist_storage_generate_download_presigned_url_count` (計數) {#tuist_storage_generate_download_presigned_url_count-count}

為遠端儲存中的物件產生下載預簽名 URL 的次數。

#### 標籤 {#tuist-storage-generate-download-presigned-url-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |

### `tuist_storage_multipart_generate_upload_part_presigned_url_duration_milliseconds` (直方圖) {#tuist_storage_multipart_generate_upload_part_presigned_url_duration_milliseconds-histogram}

為遠端儲存中的物件產生分片上傳預簽名 URL 的時間長度 (以毫秒為單位)。

#### 標籤 {#tuist-storage-multipart-generate-upload-part-presigned-url-duration-milliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |
| `part_number` | 正在上傳的物件的分片編號。 |
| `upload_id` | 分片上傳的上傳 ID。 |

### `tuist_storage_multipart_generate_upload_part_presigned_url_count` (計數) {#tuist_storage_multipart_generate_upload_part_presigned_url_count-count}

為遠端儲存空間中的物件生成分片上傳預簽名 URL 的次數。

#### 標籤 {#tuist-storage-multipart-generate-upload-part-presigned-url-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |
| `part_number` | 正在上傳的物件的分片編號。 |
| `upload_id` | 分片上傳的上傳 ID。 |

### `tuist_storage_multipart_complete_upload_duration_milliseconds` (直方圖) {#tuist_storage_multipart_complete_upload_duration_milliseconds-histogram}

完成上傳至遠端儲存空間的耗時 (以毫秒為單位)。

#### 標籤 {#tuist-storage-multipart-complete-upload-duration-milliseconds-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |
| `upload_id` | 分片上傳的上傳 ID。 |


### `tuist_storage_multipart_complete_upload_count` (計數) {#tuist_storage_multipart_complete_upload_count-count}

完成上傳至遠端儲存空間的總次數。

#### 標籤 {#tuist-storage-multipart-complete-upload-count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `object_key` | 遠端儲存空間中物件的查詢鍵。 |
| `upload_id` | 分片上傳的上傳 ID。 |

---

## 驗證指標 {#authentication-metrics}

一組與驗證相關的指標。

### `tuist_authentication_token_refresh_error_total` (計數器) {#tuist_authentication_token_refresh_error_total-counter}

權杖重新整理錯誤的總數。

#### 標籤 {#tuist-authentication-token-refresh-error-total-tags}

| 標籤 | 說明 |
|--- | ---- |
| `cli_version` | 遇到錯誤的 Tuist CLI 版本。 |
| `reason` | 權杖重新整理錯誤的原因，例如 `invalid_token_type` 或 `invalid_token`. |

---

## 專案指標 {#projects-metrics}

一組與專案相關的指標。

### `tuist_projects_total` (最後值) {#tuist_projects_total-last_value}

專案總數。

---

## 帳號指標 {#accounts-metrics}

一組與帳號 (使用者和組織) 相關的指標。

### `tuist_accounts_organizations_total` (最後值) {#tuist_accounts_organizations_total-last_value}

組織總數。

### `tuist_accounts_users_total` (last_value) {#tuist_accounts_users_total-last_value}

使用者總數。


## 資料庫指標 {#database-metrics}

與資料庫連線相關的一組指標。

Repo pool 指標在內部每 100ms 取樣一次，然後透過 `/metrics` 公開給 Prometheus。下方的 `last_value` 指標顯示在抓取時最新的連線池狀態。更下方的壓力指標是根據這些 100ms 取樣計算出的總和，這使得即使在下一次抓取前已恢復，也能更容易察覺短暫的飽和期間。

### `tuist_repo_pool_checkout_queue_length` (last_value) {#tuist_repo_pool_checkout_queue_length-last_value}

正在佇列中等待指派給資料庫連線的資料庫查詢數量。

#### 標籤 {#tuist_repo_pool_checkout_queue_length-tags}

| 標籤 | 說明 |
|--- | ---- |
| `repo` | 發出此指標的儲存庫，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底層資料庫類型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_ready_conn_count` (last_value) {#tuist_repo_pool_ready_conn_count-last_value}

準備好指派給資料庫查詢的資料庫連線數量。

#### 標籤 {#tuist_repo_pool_ready_conn_count-tags}

| 標籤 | 說明 |
|--- | ---- |
| `repo` | 發出此指標的儲存庫，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底層資料庫類型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_size` (last_value) {#tuist_repo_pool_size-last_value}

連線池中設定的連線數量。

#### 標籤 {#tuist_repo_pool_size-tags}

| 標籤 | 說明 |
|--- | ---- |
| `repo` | 發出此指標的儲存庫，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底層資料庫類型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_checkout_queue_total_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_total_samples_sum-sum}

Repo pool 輪詢的總次數（每次輪詢增加 1）。在計算忙碌或飢餓百分比時，請使用此值作為分母：`rate(busy_samples) / rate(total_samples)` 或 `rate(starved_samples) / rate(total_samples)`.

#### 標籤 {#tuist_repo_pool_checkout_queue_total_samples_sum-tags}

| 標籤 | 說明 |
|--- | ---- |
| `repo` | 發出此指標的儲存庫，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底層資料庫類型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_checkout_queue_observed_sum` (sum) {#tuist_repo_pool_checkout_queue_observed_sum-sum}

在 Repo pool 輪詢中觀察到的排隊 checkout 請求總和。這有助於偵測連線池競爭的短暫爆發，而這些情況可能僅在最新的佇列長度取樣中無法察覺。

#### 標籤 {#tuist_repo_pool_checkout_queue_observed_sum-tags}

| 標籤 | 說明 |
|--- | ---- |
| `repo` | 發出此指標的儲存庫，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底層資料庫類型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_checkout_queue_busy_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_busy_samples_sum-sum}

儲存庫集區輪詢中，至少有一個資料庫檢出請求在佇列中等待的次數。

#### 標籤 {#tuist_repo_pool_checkout_queue_busy_samples_total-tags}

| 標籤 | 說明 |
|--- | ---- |
| `repo` | 發出此指標的儲存庫，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底層資料庫類型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_checkout_queue_starved_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_starved_samples_sum-sum}

儲存庫集區輪詢中，檢出請求已排入佇列且沒有可用就緒連線的次數。此處持續增加通常表示集區已飽和。

#### 標籤 {#tuist_repo_pool_checkout_queue_starved_samples_total-tags}

| 標籤 | 說明 |
|--- | ---- |
| `repo` | 發出此指標的儲存庫，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底層資料庫類型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_db_connection_connected` (counter) {#tuist_repo_pool_db_connection_connected-counter}

已建立至資料庫的連線數量。

### `tuist_repo_pool_db_connection_disconnected` (counter) {#tuist_repo_pool_db_connection_disconnected-counter}

已從資料庫中斷的連線數量。

#### 標籤 {#tuist_repo_pool_db_connection_connected_and_disconnected-tags}

| 標籤 | 說明 |
|--- | ---- |
| `tag` | 識別發出儲存庫的 DBConnection 監聽器標籤。 |

## HTTP 指標 {#http-metrics}

一組與 Tuist 透過 HTTP 與其他服務互動相關的指標。

### `tuist_http_request_count` (counter) {#tuist_http_request_count-last_value}

傳出 HTTP 請求的數量。

### `tuist_http_request_duration_nanoseconds_sum` (sum) {#tuist_http_request_duration_nanoseconds_sum-last_value}

傳出請求持續時間的總和（包含等待分配至連線的時間）。

### `tuist_http_request_duration_nanoseconds_bucket` (distribution) {#tuist_http_request_duration_nanoseconds_bucket-distribution}
傳出請求持續時間的分佈（包含等待分配至連線的時間）。

### `tuist_http_queue_count` (counter) {#tuist_http_queue_count-counter}

已從集區中檢索的請求數量。

### `tuist_http_queue_duration_nanoseconds_sum` (總和) {#tuist_http_queue_duration_nanoseconds_sum-sum}

從連線池中取得連線所需的時間。

### `tuist_http_queue_idle_time_nanoseconds_sum` (總和) {#tuist_http_queue_idle_time_nanoseconds_sum-sum}

連線處於閒置狀態並等待被取得的時間。

### `tuist_http_queue_duration_nanoseconds_bucket` (分佈) {#tuist_http_queue_duration_nanoseconds_bucket-distribution}

從連線池中取得連線所需的時間。

### `tuist_http_queue_idle_time_nanoseconds_bucket` (分佈) {#tuist_http_queue_idle_time_nanoseconds_bucket-distribution}

連線處於閒置狀態並等待被取得的時間。

### `tuist_http_connection_count` (計數器) {#tuist_http_connection_count-counter}

已建立的連線數量。

### `tuist_http_connection_duration_nanoseconds_sum` (總和) {#tuist_http_connection_duration_nanoseconds_sum-sum}

與主機建立連線所需的時間。

### `tuist_http_connection_duration_nanoseconds_bucket` (分佈) {#tuist_http_connection_duration_nanoseconds_bucket-distribution}

與主機建立連線所需時間的分佈。

### `tuist_http_send_count` (計數器) {#tuist_http_send_count-counter}

從連線池分配連線後，已傳送的請求數量。

### `tuist_http_send_duration_nanoseconds_sum` (總和) {#tuist_http_send_duration_nanoseconds_sum-sum}

從連線池分配連線後，請求完成所需的時間。

### `tuist_http_send_duration_nanoseconds_bucket` (分佈) {#tuist_http_send_duration_nanoseconds_bucket-distribution}

從連線池分配連線後，請求完成所需時間的分佈。

### `tuist_http_receive_count` (計數器) {#tuist_http_receive_count-counter}

已傳送的請求所接收到的回應數量。

### `tuist_http_receive_duration_nanoseconds_sum` (總和) {#tuist_http_receive_duration_nanoseconds_sum-sum}

接收回應所花費的時間。

### `tuist_http_receive_duration_nanoseconds_bucket` (分佈) {#tuist_http_receive_duration_nanoseconds_bucket-distribution}

接收回應所花費時間的分佈。

### `tuist_http_queue_available_connections` (最新值) {#tuist_http_queue_available_connections-last_value}

佇列中可用的連線數量。

### `tuist_http_queue_in_use_connections` (最新值) {#tuist_http_queue_in_use_connections-last_value}

佇列中正在使用的連線數量。
