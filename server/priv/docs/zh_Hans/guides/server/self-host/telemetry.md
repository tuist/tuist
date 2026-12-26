---
{
  "title": "遥测",
  "titleTemplate": ":title | 自托管 | 服务端 | 指南 | Tuist",
  "description": "通过 Prometheus 指标、OpenTelemetry 追踪和日志转发监控你的 Tuist 服务端。"
}
---
# 遥测 {#telemetry}

Tuist 提供三种互补的可观测性信号： **指标** （Prometheus）、 **追踪** （OpenTelemetry）和 **日志** （兼容 Loki）。这三者均为可选项，可独立启用。

## 分布式追踪（OpenTelemetry） {#opentelemetry}

Tuist 支持 [OpenTelemetry](https://opentelemetry.io/) 用于分布式追踪。启用后，服务端会发出 HTTP 请求（Phoenix 和 Bandit）、数据库查询（Ecto）、出站 HTTP 调用（Finch）以及 Broadway 消息处理的追踪数据。这些追踪数据可帮助你了解请求延迟、识别慢查询并跨服务跟踪请求。

### 配置 {#opentelemetry-configuration}

设置以下环境变量以启用追踪数据导出：

| 环境变量 | 描述 | 是否必需 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | OpenTelemetry Collector 的 gRPC 端点（例如 Grafana Alloy、Jaeger 或任何兼容 OTLP 的 collector） | 否 | | `http://localhost:4317` |

未设置此变量时，追踪功能将禁用，且不会产生任何开销。

### 已插桩的库 {#opentelemetry-instrumented-libraries}

启用追踪后，以下库会自动进行插桩：

- **Bandit** -- HTTP 服务器连接跨度
- **Phoenix** -- 请求生命周期跨度（控制器操作、LiveView）
- **Ecto** -- 包含查询元数据的数据库查询跨度
- **Finch** -- 出站 HTTP 客户端请求跨度
- **Broadway** -- 消息处理管道跨度

### 使用 Grafana Alloy 的示例设置 {#opentelemetry-alloy-example}

如果你使用 [Grafana Alloy](https://grafana.com/docs/alloy/latest/) 作为你的 collector，请将其配置为接收 OTLP 追踪数据并转发到你的追踪后端（例如 Grafana Cloud Tempo）：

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

然后将 `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` 设置为指向 Alloy 实例，例如 `http://alloy:4317`.

## 日志转发 (Loki) {#log-forwarding}

Tuist 可将应用日志转发至兼容 [Loki](https://grafana.com/oss/loki/) 的端点。这允许你将日志与指标和追踪数据集中在一起，从而获得完整的可观测性视图。日志通过 Loki HTTP 推送 API (`/loki/api/v1/push`) 推送，并包含 `app`, 、`env` 和 `level` 标签.

### 配置 {#log-forwarding-configuration}

| 环境变量 | 描述 | 是否必需 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_LOKI_URL` | 兼容 Loki 的推送 API 端点的基础 URL | 否 | | `http://localhost:3100` |

未设置此变量时，日志转发将被禁用。

### 使用 Grafana Alloy 的示例设置 {#log-forwarding-alloy-example}

Grafana Alloy 可使用其 [`loki.source.api`](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.source.api/)  组件：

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

然后设置 `TUIST_LOKI_URL=http://alloy:3100`.

如果 Loki 实例暴露了推送 API，你也可以将 `TUIST_LOKI_URL` 直接指向该实例。

## Prometheus 指标 {#prometheus-metrics}

你可以使用 [Prometheus](https://prometheus.io/)  和诸如 [Grafana](https://grafana.com/)  之类的可视化工具来创建满足你需求的自定义仪表盘。Prometheus 指标通过 9091 端口的 `/metrics` 端点提供。Prometheus 的 [scrape_interval](https://prometheus.io/docs/introduction/first_steps/#configuring-prometheus)  应设置为小于 10_000 秒（我们建议设置为 30 秒，以在可观测性和指标采集成本之间取得平衡）。

## 真实用户监控 {#real-user-monitoring}

Tuist 可使用 [Grafana Faro](https://grafana.com/oss/faro/)  Web SDK 报告营销网站、文档和仪表盘的浏览器性能，该 SDK 已打包在提供的 JavaScript 中。它会捕获 Core Web Vitals（包括最大内容绘制）、未捕获错误和页面浏览量，并将其发送到 [Faro 接收器](https://grafana.com/docs/alloy/latest/reference/components/faro/faro.receiver/) （由你运行），例如 Grafana Alloy 中的 `faro.receiver` 组件，它会将数据转发到 Loki 和 Tempo。

### 配置 {#real-user-monitoring-configuration}

| 环境变量 | 描述 | 是否必需 | 默认值 | 示例 |
| --- | --- | --- | --- | --- |
| `TUIST_FARO_COLLECTOR_URL` | 浏览器发送 Faro 负载的 URL | 否 | | `/-/faro` |

> [!NOTE]
> 仅当设置了 `TUIST_FARO_COLLECTOR_URL` 时才会启用真实用户监控。否则，不会收集任何浏览器遥测数据，也不会加载任何第三方脚本。

使用 `/-/faro` 等同源路径可避免跨域请求，并保持浏览器的内容安全策略不变。请通过你的入口将其指向 Faro 接收器。

### 收集的数据 {#real-user-monitoring-collected}

- **Web 指标**: LCP、CLS、INP、FCP 和 TTFB，由浏览器自动捕获
- **页面浏览量**: 在页面加载和 Phoenix LiveView 导航时记录
- **视图**: 每个有效负载都会携带生成它的来源部分 - `marketing`, `docs`, `dashboard` 或 `api-docs`
- **错误**: 未捕获的异常和未处理的 Promise 拒绝

### 隐私注意事项 {#real-user-monitoring-privacy}

- 不附加用户身份：有效负载不包含用户 ID、邮箱或账户信息
- 会话不会跨访问持久化，因此不会向浏览器存储写入任何内容
- 控制台捕获处于关闭状态，因此应用日志输出绝不会从浏览器发送

## Elixir 指标 {#elixir-metrics}

默认情况下，我们包含 Elixir 运行时、BEAM、Elixir 以及我们使用的部分库的指标。以下是你可以看到的一些指标：

- [Application](https://hexdocs.pm/prom_ex/PromEx.Plugins.Application.html)
- [BEAM](https://hexdocs.pm/prom_ex/PromEx.Plugins.Beam.html)
- [Phoenix](https://hexdocs.pm/prom_ex/PromEx.Plugins.Phoenix.html)
- [Phoenix LiveView](https://hexdocs.pm/prom_ex/PromEx.Plugins.PhoenixLiveView.html)
- [Ecto](https://hexdocs.pm/prom_ex/PromEx.Plugins.Ecto.html)
- [Oban](https://hexdocs.pm/prom_ex/PromEx.Plugins.Oban.html)

我们建议查阅这些页面，了解可用的指标及其使用方法。

## 运行指标 {#runs-metrics}

一组与 Tuist 运行相关的指标。

### `tuist_runs_total`（计数器） {#tuist_runs_total-counter}

Tuist 运行的总次数。

#### 标签 {#tuist-runs-total-tags}

| 标签 | 描述 |
|--- | ---- |
| `name` | 运行的 `tuist` 命令名称，例如 `build`, `test` 等。 |
| `is_ci` | 一个布尔值，指示执行环境是 CI 还是开发者的机器。 |
| `status` | `success` 时为 `0`, `failure` 时为 `1`. |

### `tuist_runs_duration_milliseconds`（直方图） {#tuist_runs_duration_milliseconds-histogram}

每次 tuist 运行的总时长（毫秒）。

#### 标签 {#tuist-runs-duration-miliseconds-tags}

| 标签 | 描述 |
|--- | ---- |
| `name` | 运行的 `tuist` 命令名称，例如 `build`, `test` 等。 |
| `is_ci` | 一个布尔值，指示执行环境是 CI 还是开发者的机器。 |
| `status` | `success` 时为 `0`, `failure` 时为 `1`. |

## 缓存指标 {#cache-metrics}

一组与 Tuist Cache 相关的指标。

### `tuist_cache_events_total`（计数器） {#tuist_cache_events_total-counter}

二进制缓存事件的总数。

#### 标签 {#tuist-cache-events-total-tags}

| 标签 | 描述 |
|--- | ---- |
| `event_type` | 可以是 `local_hit`, `remote_hit` 或 `miss`. |

### `tuist_cache_uploads_total`（计数器） {#tuist_cache_uploads_total-counter}

上传到二进制缓存的次数。

### `tuist_cache_uploaded_bytes`（总和） {#tuist_cache_uploaded_bytes-sum}

上传到二进制缓存的字节数。

### `tuist_cache_downloads_total`（计数器） {#tuist_cache_downloads_total-counter}

二进制缓存的下载次数。

### `tuist_cache_downloaded_bytes`（总和） {#tuist_cache_downloaded_bytes-sum}

从二进制缓存下载的字节数。

---

## Previews 指标 {#previews-metrics}

一组与 previews 功能相关的指标。

### `tuist_previews_uploads_total`（总和） {#tuist_previews_uploads_total-counter}

上传的 previews 总数。

### `tuist_previews_downloads_total`（总和） {#tuist_previews_downloads_total-counter}

下载的 previews 总数。

---

## 存储指标 {#storage-metrics}

一组与远程存储（如 s3）中构建产物存储相关的指标。

> [!TIP]
> 这些指标有助于了解存储操作的性能并识别潜在的瓶颈。


### `tuist_storage_get_object_size_size_bytes`（直方图） {#tuist_storage_get_object_size_size_bytes-histogram}

从远程存储获取的对象大小（以字节为单位）。

#### 标签 {#tuist-storage-get-object-size-size-bytes-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |


### `tuist_storage_get_object_size_duration_miliseconds`（直方图） {#tuist_storage_get_object_size_duration_miliseconds-histogram}

从远程存储获取对象大小的耗时（毫秒）。

#### 标签 {#tuist-storage-get-object-size-duration-miliseconds-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |


### `tuist_storage_get_object_size_count`（计数器） {#tuist_storage_get_object_size_count-counter}

从远程存储获取对象大小的次数。

#### 标签 {#tuist-storage-get-object-size-count-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |

### `tuist_storage_delete_all_objects_duration_milliseconds`（直方图） {#tuist_storage_delete_all_objects_duration_milliseconds-histogram}

从远程存储删除所有对象的耗时（毫秒）。

#### 标签 {#tuist-storage-delete-all-objects-duration-milliseconds-tags}

| 标签 | 描述 |
|--- | ---- |
| `project_slug` | 远程存储中对象的查找键。 |


### `tuist_storage_delete_all_objects_count`（计数器） {#tuist_storage_delete_all_objects_count-counter}

从远程存储删除所有项目对象的次数。

#### 标签 {#tuist-storage-delete-all-objects-count-tags}

| 标签 | 描述 |
|--- | ---- |
| `project_slug` | 远程存储中对象的查找键。 |


### `tuist_storage_multipart_start_upload_duration_milliseconds`（直方图） {#tuist_storage_multipart_start_upload_duration_milliseconds-histogram}

向远程存储启动上传的耗时（毫秒）。

#### 标签 {#tuist-storage-multipart-start-upload-duration-milliseconds-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |

### `tuist_storage_multipart_start_upload_duration_count`（计数器） {#tuist_storage_multipart_start_upload_duration_count-counter}

向远程存储启动上传的次数。

#### 标签 {#tuist-storage-multipart-start-upload-duration-count-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |


### `tuist_storage_get_object_as_string_duration_milliseconds` (直方图) {#tuist_storage_get_object_as_string_duration_milliseconds-histogram}

标签

#### 标签 {#tuist-storage-get-object-as-string-duration-milliseconds-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |

### `tuist_storage_get_object_as_string_count`（计数） {#tuist_storage_get_object_as_string_count-count}

从远程存储中以字符串形式获取对象的次数。

#### 标签 {#tuist-storage-get-object-as-string-count-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |


### `tuist_storage_check_object_existence_duration_milliseconds`（直方图） {#tuist_storage_check_object_existence_duration_milliseconds-histogram}

检查远程存储中对象是否存在的耗时（毫秒）。

#### 标签 {#tuist-storage-check-object-existence-duration-milliseconds-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |

### `tuist_storage_check_object_existence_count`（计数） {#tuist_storage_check_object_existence_count-count}

检查远程存储中对象是否存在的次数。

#### 标签 {#tuist-storage-check-object-existence-count-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |

### `tuist_storage_generate_download_presigned_url_duration_milliseconds`（直方图） {#tuist_storage_generate_download_presigned_url_duration_milliseconds-histogram}

为远程存储中的对象生成下载预签名URL的耗时（毫秒）。

#### 标签 {#tuist-storage-generate-download-presigned-url-duration-milliseconds-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |


### `tuist_storage_generate_download_presigned_url_count`（计数） {#tuist_storage_generate_download_presigned_url_count-count}

为远程存储中的对象生成下载预签名URL的次数。

#### 标签 {#tuist-storage-generate-download-presigned-url-count-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |

### `tuist_storage_multipart_generate_upload_part_presigned_url_duration_milliseconds`（直方图） {#tuist_storage_multipart_generate_upload_part_presigned_url_duration_milliseconds-histogram}

为远程存储中的对象生成部分上传预签名URL的耗时（毫秒）。

#### 标签 {#tuist-storage-multipart-generate-upload-part-presigned-url-duration-milliseconds-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |
| `part_number` | 正在上传的对象分片编号。 |
| `upload_id` | 分片上传的上传 ID。 |

### `tuist_storage_multipart_generate_upload_part_presigned_url_count` (count) {#tuist_storage_multipart_generate_upload_part_presigned_url_count-count}

为远程存储中的对象生成分片上传预签名 URL 的次数。

#### 标签 {#tuist-storage-multipart-generate-upload-part-presigned-url-count-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |
| `part_number` | 正在上传的对象分片编号。 |
| `upload_id` | 分片上传的上传 ID。 |

### `tuist_storage_multipart_complete_upload_duration_milliseconds` (histogram) {#tuist_storage_multipart_complete_upload_duration_milliseconds-histogram}

完成向远程存储上传的耗时（毫秒）。

#### 标签 {#tuist-storage-multipart-complete-upload-duration-milliseconds-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |
| `upload_id` | 分片上传的上传 ID。 |


### `tuist_storage_multipart_complete_upload_count` (count) {#tuist_storage_multipart_complete_upload_count-count}

向远程存储完成上传的总次数。

#### 标签 {#tuist-storage-multipart-complete-upload-count-tags}

| 标签 | 描述 |
|--- | ---- |
| `object_key` | 远程存储中对象的查找键。 |
| `upload_id` | 分片上传的上传 ID。 |

---

## 身份验证指标 {#authentication-metrics}

一组与身份验证相关的指标。

### `tuist_authentication_token_refresh_error_total` (counter) {#tuist_authentication_token_refresh_error_total-counter}

令牌刷新错误总数。

#### 标签 {#tuist-authentication-token-refresh-error-total-tags}

| 标签 | 描述 |
|--- | ---- |
| `cli_version` | 遇到错误的 Tuist CLI 版本。 |
| `reason` | 令牌刷新错误的原因，例如 `invalid_token_type` 或 `invalid_token`. |

---

## 项目指标 {#projects-metrics}

一组与项目相关的指标。

### `tuist_projects_total` (last_value) {#tuist_projects_total-last_value}

项目总数。

---

## 账户指标 {#accounts-metrics}

一组与账户（用户和组织）相关的指标。

### `tuist_accounts_organizations_total` (last_value) {#tuist_accounts_organizations_total-last_value}

组织总数。

### `tuist_accounts_users_total` (last_value) {#tuist_accounts_users_total-last_value}

用户总数。


## 数据库指标 {#database-metrics}

与数据库连接相关的一组指标。

仓库连接池指标在内部每 100ms 采样一次，然后通过 `/metrics` 端点暴露给 Prometheus。下方的 `last_value` 指标显示抓取时连接池的最新状态。更下方的压力指标是由这些 100ms 采样值累加得出的，这使得即使连接池在下一次抓取前已恢复，也更容易发现短暂的饱和窗口。

### `tuist_repo_pool_checkout_queue_length` (last_value) {#tuist_repo_pool_checkout_queue_length-last_value}

在队列中等待分配给数据库连接的数据库查询数量。

#### 标签 {#tuist_repo_pool_checkout_queue_length-tags}

| 标签 | 描述 |
|--- | ---- |
| `repo` | 发出该指标的仓库，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底层数据库类型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_ready_conn_count` (last_value) {#tuist_repo_pool_ready_conn_count-last_value}

准备好分配给数据库查询的数据库连接数量。

#### 标签 {#tuist_repo_pool_ready_conn_count-tags}

| 标签 | 描述 |
|--- | ---- |
| `repo` | 发出该指标的仓库，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底层数据库类型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_size` (last_value) {#tuist_repo_pool_size-last_value}

连接池中配置的连接数。

#### 标签 {#tuist_repo_pool_size-tags}

| 标签 | 描述 |
|--- | ---- |
| `repo` | 发出该指标的仓库，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底层数据库类型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_checkout_queue_total_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_total_samples_sum-sum}

仓库连接池轮询的总次数（每次轮询增加 1）。在计算繁忙或饥饿百分比时，请将其用作分母：`rate(busy_samples) / rate(total_samples)` 或 `rate(starved_samples) / rate(total_samples)`.

#### 标签 {#tuist_repo_pool_checkout_queue_total_samples_sum-tags}

| 标签 | 描述 |
|--- | ---- |
| `repo` | 发出该指标的仓库，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底层数据库类型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_checkout_queue_observed_sum` (sum) {#tuist_repo_pool_checkout_queue_observed_sum-sum}

在仓库连接池轮询中观察到的排队签出请求的总和。这有助于检测连接池争用的短暂爆发，而这些情况可能仅凭最新的队列长度样本无法察觉。

#### 标签 {#tuist_repo_pool_checkout_queue_observed_sum-tags}

| 标签 | 描述 |
|--- | ---- |
| `repo` | 发出该指标的仓库，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底层数据库类型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_checkout_queue_busy_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_busy_samples_sum-sum}

仓库池轮询中至少有一个数据库签出请求在队列中等待的次数。

#### 标签 {#tuist_repo_pool_checkout_queue_busy_samples_total-tags}

| 标签 | 描述 |
|--- | ---- |
| `repo` | 发出该指标的仓库，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底层数据库类型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_checkout_queue_starved_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_starved_samples_sum-sum}

仓库池轮询中签出请求排队且没有可用就绪连接的次数。此处持续增加通常意味着连接池已饱和。

#### 标签 {#tuist_repo_pool_checkout_queue_starved_samples_total-tags}

| 标签 | 描述 |
|--- | ---- |
| `repo` | 发出该指标的仓库，例如 `postgres`, `clickhouse_read` 或 `clickhouse_write`. |
| `database` | 底层数据库类型，例如 `postgres` 或 `clickhouse`. |

### `tuist_repo_pool_db_connection_connected` (counter) {#tuist_repo_pool_db_connection_connected-counter}

已建立到数据库的连接数。

### `tuist_repo_pool_db_connection_disconnected` (counter) {#tuist_repo_pool_db_connection_disconnected-counter}

已从数据库断开的连接数。

#### 标签 {#tuist_repo_pool_db_connection_connected_and_disconnected-tags}

| 标签 | 描述 |
|--- | ---- |
| `tag` | 标识发出指标的仓库的 DBConnection 监听器标签。 |

## HTTP 指标 {#http-metrics}

与 Tuist 通过 HTTP 与其他服务交互相关的一组指标。

### `tuist_http_request_count` (counter) {#tuist_http_request_count-last_value}

发出的 HTTP 请求数。

### `tuist_http_request_duration_nanoseconds_sum` (sum) {#tuist_http_request_duration_nanoseconds_sum-last_value}

发出请求的持续时间总和（包括等待分配连接的时间）。

### `tuist_http_request_duration_nanoseconds_bucket` (distribution) {#tuist_http_request_duration_nanoseconds_bucket-distribution}
发出请求持续时间的分布（包括等待分配连接的时间）。

### `tuist_http_queue_count` (counter) {#tuist_http_queue_count-counter}

从连接池中检索到的请求数。

### `tuist_http_queue_duration_nanoseconds_sum`（总和） {#tuist_http_queue_duration_nanoseconds_sum-sum}

从连接池中检索连接所需的时间。

### `tuist_http_queue_idle_time_nanoseconds_sum`（总和） {#tuist_http_queue_idle_time_nanoseconds_sum-sum}

连接处于空闲状态等待被检索的时间。

### `tuist_http_queue_duration_nanoseconds_bucket`（分布） {#tuist_http_queue_duration_nanoseconds_bucket-distribution}

从连接池中检索连接所需的时间。

### `tuist_http_queue_idle_time_nanoseconds_bucket`（分布） {#tuist_http_queue_idle_time_nanoseconds_bucket-distribution}

连接处于空闲状态等待被检索的时间。

### `tuist_http_connection_count`（计数器） {#tuist_http_connection_count-counter}

已建立的连接数。

### `tuist_http_connection_duration_nanoseconds_sum`（总和） {#tuist_http_connection_duration_nanoseconds_sum-sum}

与主机建立连接所需的时间。

### `tuist_http_connection_duration_nanoseconds_bucket`（分布） {#tuist_http_connection_duration_nanoseconds_bucket-distribution}

与主机建立连接所需时间的分布。

### `tuist_http_send_count`（计数器） {#tuist_http_send_count-counter}

从连接池分配连接后已发送的请求数。

### `tuist_http_send_duration_nanoseconds_sum`（总和） {#tuist_http_send_duration_nanoseconds_sum-sum}

从连接池分配连接后，请求完成所需的时间。

### `tuist_http_send_duration_nanoseconds_bucket`（分布） {#tuist_http_send_duration_nanoseconds_bucket-distribution}

从连接池分配连接后，请求完成所需时间的分布。

### `tuist_http_receive_count`（计数器） {#tuist_http_receive_count-counter}

已发送请求所接收到的响应数。

### `tuist_http_receive_duration_nanoseconds_sum`（总和） {#tuist_http_receive_duration_nanoseconds_sum-sum}

接收响应所花费的时间。

### `tuist_http_receive_duration_nanoseconds_bucket`（分布） {#tuist_http_receive_duration_nanoseconds_bucket-distribution}

接收响应所花费时间的分布。

### `tuist_http_queue_available_connections`（最新值） {#tuist_http_queue_available_connections-last_value}

队列中可用的连接数。

### `tuist_http_queue_in_use_connections`（最新值） {#tuist_http_queue_in_use_connections-last_value}

队列中正在使用的连接数。
