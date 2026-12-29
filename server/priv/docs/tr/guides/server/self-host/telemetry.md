---
{
  "title": "Telemetri",
  "titleTemplate": ":title | Kendi Sunucunuzda Barındırma | Sunucu | Kılavuzlar | Tuist",
  "description": "Tuist sunucunuzu Prometheus metrikleri, OpenTelemetry izleri ve günlük yönlendirme ile izleyin."
}
---
# Telemetri {#telemetry}

Tuist üç tamamlayıcı gözlemlenebilirlik sinyali sağlar: **metrikler** (Prometheus), **izler** (OpenTelemetry) ve **günlükler** (Loki uyumlu). Bu üçünün tamamı isteğe bağlıdır ve bağımsız olarak etkinleştirilebilir.

## Dağıtık izleme (OpenTelemetry) {#opentelemetry}

Tuist, dağıtık izleme için [OpenTelemetry'yi](https://opentelemetry.io/) destekler. Etkinleştirildiğinde, sunucu HTTP istekleri (Phoenix ve Bandit), veritabanı sorguları (Ecto), giden HTTP çağrıları (Finch) ve Broadway mesaj işleme için izler yayımlar. Bu izler, istek gecikmesini anlamanıza, yavaş sorguları belirlemenize ve istekleri hizmetler arasında takip etmenize olanak tanır.

### Yapılandırma {#opentelemetry-configuration}

İz dışa aktarımını etkinleştirmek için aşağıdaki ortam değişkenini ayarlayın:

| Ortam değişkeni | Açıklama | Zorunlu | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | Bir OpenTelemetry Collector'ın gRPC uç noktası (örn. Grafana Alloy, Jaeger veya OTLP uyumlu herhangi bir toplayıcı) | Hayır | | `http://localhost:4317` |

Bu değişken ayarlanmadığında izleme devre dışı kalır ve hiçbir ek yük getirmez.

### Enstrümante edilen kütüphaneler {#opentelemetry-instrumented-libraries}

İzleme etkinleştirildiğinde aşağıdaki kütüphaneler otomatik olarak enstrümante edilir:

- **Bandit** -- HTTP sunucu bağlantı span'ları
- **Phoenix** -- İstek yaşam döngüsü span'ları (denetleyici eylemleri, LiveView)
- **Ecto** -- Sorgu meta verileriyle birlikte veritabanı sorgu span'ları
- **Finch** -- Giden HTTP istemci istek span'ları
- **Broadway** -- Mesaj işleme ardışık düzen span'ları

### Grafana Alloy ile örnek kurulum {#opentelemetry-alloy-example}

Eğer [Grafana Alloy](https://grafana.com/docs/alloy/latest/) toplayıcınız olarak kullanıyorsanız, OTLP izlerini alacak ve bunları izleme arka ucunuza (örn. Grafana Cloud Tempo) iletecek şekilde yapılandırın:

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

Ardından, Alloy örneğine işaret etmesi için `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` değişkenini ayarlayın, örn. `http://alloy:4317`.

## Günlük yönlendirme (Loki) {#log-forwarding}

Tuist, uygulama günlüklerini [Loki](https://grafana.com/oss/loki/)-uyumlu bir uç noktaya iletebilir. Bu, günlükleri metrikleriniz ve izlerinizle birlikte merkezileştirerek eksiksiz bir gözlemlenebilirlik görünümü sağlar. Günlükler, Loki HTTP push API'si (`/loki/api/v1/push`) üzerinden gönderilir ve `app`, `env` ve `level`.

### Yapılandırma {#log-forwarding-configuration}

| Ortam değişkeni | Açıklama | Zorunlu | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_LOKI_URL` | Loki uyumlu bir push API uç noktasının temel URL'si | Hayır | | `http://localhost:3100` |

Bu değişken ayarlanmadığında günlük yönlendirme devre dışı kalır.

### Grafana Alloy ile örnek kurulum {#log-forwarding-alloy-example}

Grafana Alloy, kendi [`loki.source.api`](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.source.api/) bileşenini kullanarak yerel bir günlük rölesi olarak çalışabilir:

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

Ardından `TUIST_LOKI_URL=http://alloy:3100` olarak ayarlayın.

Push API'yi kullanıma açıyorsa `TUIST_LOKI_URL` değişkenini doğrudan bir Loki örneğine de yönlendirebilirsiniz.

## Prometheus metrikleri {#prometheus-metrics}

Tuist sunucusu tarafından toplanan metrikleri [Prometheus](https://prometheus.io/) ve [Grafana](https://grafana.com/) gibi bir görselleştirme aracıyla ihtiyaçlarınıza özel bir pano oluşturmak için kullanabilirsiniz. Prometheus metrikleri, 9091 numaralı bağlantı noktasındaki `/metrics` uç noktası üzerinden sunulur. Prometheus'un [scrape_interval](https://prometheus.io/docs/introduction/first_steps/#configuring-prometheus) değeri 10_000 saniyeden daha az olarak ayarlanmalıdır (gözlemlenebilirlik ile metrik toplama maliyetlerini dengelemek için 30 saniye öneriyoruz).

## Gerçek kullanıcı izleme {#real-user-monitoring}

Tuist, pazarlama sitesi, belgeler ve panodaki tarayıcı performansını [Grafana Faro](https://grafana.com/oss/faro/) Web SDK'sını kullanarak raporlayabilir. Sunulan JavaScript'e paketlenmiş olan bu SDK; Core Web Vitals (En Büyük İçerikli Boyama dahil), yakalanmamış hatalar ve sayfa görüntülemelerini yakalar ve bunları [bir Faro alıcısına](https://grafana.com/docs/alloy/latest/reference/components/faro/faro.receiver/) gönderir — örneğin Loki ve Tempo'ya ileten Grafana Alloy'daki `faro.receiver` bileşeni gibi.

### Yapılandırma {#real-user-monitoring-configuration}

| Ortam değişkeni | Açıklama | Zorunlu | Varsayılan | Örnek |
| --- | --- | --- | --- | --- |
| `TUIST_FARO_COLLECTOR_URL` | Tarayıcının Faro yüklerini gönderdiği URL | Hayır | | `/-/faro` |

> [!NOTE]
> Gerçek kullanıcı izleme yalnızca `TUIST_FARO_COLLECTOR_URL` ayarlandığında etkinleştirilir. Bu ayarlanmadığında hiçbir tarayıcı telemetrisi toplanmaz ve üçüncü taraf betik yüklenmez.

`/-/faro` gibi aynı kökene sahip bir yol, kökler arası istekleri önler ve tarayıcının İçerik Güvenliği Politikasını değişmeden korur. Giriş noktanız üzerinden Faro alıcınıza yönlendirin.

### Neler toplanır {#real-user-monitoring-collected}

- **Web Vitals**: Tarayıcı tarafından otomatik olarak yakalanan LCP, CLS, INP, FCP ve TTFB
- **Sayfa görüntülemeleri**: yükleme sırasında ve Phoenix LiveView gezinmesinde kaydedilir
- **Görünümler**: her yük, onu oluşturan bölümü taşır - `marketing`, `docs`, `dashboard` veya `api-docs`
- **Hatalar**: yakalanmamış istisnalar ve işlenmemiş promise redleri

### Gizlilik hususları {#real-user-monitoring-privacy}

- Hiçbir kullanıcı kimliği eklenmez: yükler kullanıcı kimliği, e-posta veya hesap bilgisi taşımaz
- Oturumlar ziyaretler arasında kalıcı hale getirilmez, bu nedenle tarayıcı depolamasına hiçbir şey yazılmaz
- Konsol yakalama kapalıdır, bu nedenle uygulama günlüğü çıktısı tarayıcıdan hiçbir zaman gönderilmez

## Elixir metrikleri {#elixir-metrics}

Varsayılan olarak Elixir çalışma zamanı, BEAM, Elixir ve kullandığımız bazı kütüphanelerin metriklerini dahil ediyoruz. Aşağıdakiler, görmeyi bekleyebileceğiniz metriklerden bazılarıdır:

- [Uygulama](https://hexdocs.pm/prom_ex/PromEx.Plugins.Application.html)
- [BEAM](https://hexdocs.pm/prom_ex/PromEx.Plugins.Beam.html)
- [Phoenix](https://hexdocs.pm/prom_ex/PromEx.Plugins.Phoenix.html)
- [Phoenix LiveView](https://hexdocs.pm/prom_ex/PromEx.Plugins.PhoenixLiveView.html)
- [Ecto](https://hexdocs.pm/prom_ex/PromEx.Plugins.Ecto.html)
- [Oban](https://hexdocs.pm/prom_ex/PromEx.Plugins.Oban.html)

Hangi metriklerin mevcut olduğunu ve nasıl kullanılacağını öğrenmek için bu sayfaları incelemenizi öneririz.

## Çalıştırma metrikleri {#runs-metrics}

Tuist Çalıştırmalarıyla ilgili bir metrik kümesi.

### `tuist_runs_total` (sayaç) {#tuist_runs_total-counter}

Toplam Tuist Çalıştırması sayısı.

#### Etiketler {#tuist-runs-total-tags}

| Etiket | Açıklama |
|--- | ---- |
| `name` | Çalıştırılan `tuist` komutunun adı, örneğin `build`, `test` vb. |
| `is_ci` | Yürütücünün bir CI mı yoksa geliştirici makinesi mi olduğunu belirten bir boolean. |
| `status` | `success` durumunda `0`, `failure` durumunda `1`. |

### `tuist_runs_duration_milliseconds` (histogram) {#tuist_runs_duration_milliseconds-histogram}

Her tuist çalıştırmasının toplam süresi milisaniye cinsinden.

#### Etiketler {#tuist-runs-duration-miliseconds-tags}

| Etiket | Açıklama |
|--- | ---- |
| `name` | Çalıştırılan `tuist` komutunun adı, örneğin `build`, `test` vb. |
| `is_ci` | Yürütücünün bir CI mı yoksa geliştirici makinesi mi olduğunu belirten bir boolean. |
| `status` | `success` durumunda `0`, `failure` durumunda `1`. |

## Önbellek metrikleri {#cache-metrics}

Tuist Önbelleği ile ilgili bir metrik kümesi.

### `tuist_cache_events_total` (sayaç) {#tuist_cache_events_total-counter}

İkili önbellek olaylarının toplam sayısı.

#### Etiketler {#tuist-cache-events-total-tags}

| Etiket | Açıklama |
|--- | ---- |
| `event_type` | `local_hit`,, `remote_hit` veya `miss` olabilir. |

### `tuist_cache_uploads_total` (sayaç) {#tuist_cache_uploads_total-counter}

İkili önbelleğe yapılan yükleme sayısı.

### `tuist_cache_uploaded_bytes` (toplam) {#tuist_cache_uploaded_bytes-sum}

İkili önbelleğe yüklenen bayt sayısı.

### `tuist_cache_downloads_total` (sayaç) {#tuist_cache_downloads_total-counter}

İkili önbellek indirme sayısı.

### `tuist_cache_downloaded_bytes` (toplam) {#tuist_cache_downloaded_bytes-sum}

İkili önbellekten indirilen bayt sayısı.

---

## Önizleme metrikleri {#previews-metrics}

Önizlemeler özelliğiyle ilgili bir metrik kümesi.

### `tuist_previews_uploads_total` (toplam) {#tuist_previews_uploads_total-counter}

Yüklenen önizlemelerin toplam sayısı.

### `tuist_previews_downloads_total` (toplam) {#tuist_previews_downloads_total-counter}

İndirilen önizlemelerin toplam sayısı.

---

## Depolama metrikleri {#storage-metrics}

Uzak bir depolama alanındaki (örn. s3) yapıtların depolanmasıyla ilgili bir metrik kümesi.

> [!TIP]
> Bu metrikler, depolama işlemlerinin performansını anlamak ve olası darboğazları tespit etmek için faydalıdır.


### `tuist_storage_get_object_size_size_bytes` (histogram) {#tuist_storage_get_object_size_size_bytes-histogram}

Uzak depolama alanından getirilen bir nesnenin bayt cinsinden boyutu.

#### Etiketler {#tuist-storage-get-object-size-size-bytes-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |


### `tuist_storage_get_object_size_duration_miliseconds` (histogram) {#tuist_storage_get_object_size_duration_miliseconds-histogram}

Uzak depolamadan bir nesne boyutunu getirme süresi (milisaniye cinsinden).

#### Etiketler {#tuist-storage-get-object-size-duration-miliseconds-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |


### `tuist_storage_get_object_size_count` (sayaç) {#tuist_storage_get_object_size_count-counter}

Uzak depolamadan bir nesne boyutunun getirilme sayısı.

#### Etiketler {#tuist-storage-get-object-size-count-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |

### `tuist_storage_delete_all_objects_duration_milliseconds` (histogram) {#tuist_storage_delete_all_objects_duration_milliseconds-histogram}

Uzak depolamadan tüm nesnelerin silinme süresi (milisaniye cinsinden).

#### Etiketler {#tuist-storage-delete-all-objects-duration-milliseconds-tags}

| Etiket | Açıklama |
|--- | ---- |
| `project_slug` | Nesneleri silinen projenin proje slug'ı. |


### `tuist_storage_delete_all_objects_count` (sayaç) {#tuist_storage_delete_all_objects_count-counter}

Uzak depolamadan tüm proje nesnelerinin silinme sayısı.

#### Etiketler {#tuist-storage-delete-all-objects-count-tags}

| Etiket | Açıklama |
|--- | ---- |
| `project_slug` | Nesneleri silinen projenin proje slug'ı. |


### `tuist_storage_multipart_start_upload_duration_milliseconds` (histogram) {#tuist_storage_multipart_start_upload_duration_milliseconds-histogram}

Uzak depolamaya bir yükleme başlatma süresi (milisaniye cinsinden).

#### Etiketler {#tuist-storage-multipart-start-upload-duration-milliseconds-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |

### `tuist_storage_multipart_start_upload_duration_count` (sayaç) {#tuist_storage_multipart_start_upload_duration_count-counter}

Uzak depolamaya bir yükleme başlatma sayısı.

#### Etiketler {#tuist-storage-multipart-start-upload-duration-count-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |


### `tuist_storage_get_object_as_string_duration_milliseconds` (histogram) {#tuist_storage_get_object_as_string_duration_milliseconds-histogram}

Uzak depolamadan bir nesneyi dize olarak getirme süresi (milisaniye cinsinden).

#### Etiketler {#tuist-storage-get-object-as-string-duration-milliseconds-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |

### `tuist_storage_get_object_as_string_count` (sayım) {#tuist_storage_get_object_as_string_count-count}

Uzak depolamadan bir nesnenin dize olarak getirilme sayısı.

#### Etiketler {#tuist-storage-get-object-as-string-count-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |


### `tuist_storage_check_object_existence_duration_milliseconds` (histogram) {#tuist_storage_check_object_existence_duration_milliseconds-histogram}

Uzak depolamada bir nesnenin varlığının kontrol edilme süresi (milisaniye cinsinden).

#### Etiketler {#tuist-storage-check-object-existence-duration-milliseconds-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |

### `tuist_storage_check_object_existence_count` (sayım) {#tuist_storage_check_object_existence_count-count}

Uzak depolamada bir nesnenin varlığının kontrol edilme sayısı.

#### Etiketler {#tuist-storage-check-object-existence-count-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |

### `tuist_storage_generate_download_presigned_url_duration_milliseconds` (histogram) {#tuist_storage_generate_download_presigned_url_duration_milliseconds-histogram}

Uzak depolamadaki bir nesne için indirme ön imzalı URL'si oluşturma süresi (milisaniye cinsinden).

#### Etiketler {#tuist-storage-generate-download-presigned-url-duration-milliseconds-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |


### `tuist_storage_generate_download_presigned_url_count` (sayım) {#tuist_storage_generate_download_presigned_url_count-count}

Uzak depolamadaki bir nesne için indirme ön imzalı URL'si oluşturma sayısı.

#### Etiketler {#tuist-storage-generate-download-presigned-url-count-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |

### `tuist_storage_multipart_generate_upload_part_presigned_url_duration_milliseconds` (histogram) {#tuist_storage_multipart_generate_upload_part_presigned_url_duration_milliseconds-histogram}

Uzak depolamadaki bir nesne için parça yükleme ön imzalı URL'si oluşturma süresi (milisaniye cinsinden).

#### Etiketler {#tuist-storage-multipart-generate-upload-part-presigned-url-duration-milliseconds-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |
| `part_number` | Yüklenen nesnenin parça numarası. |
| `upload_id` | Çok parçalı yüklemenin yükleme kimliği. |

### `tuist_storage_multipart_generate_upload_part_presigned_url_count` (sayım) {#tuist_storage_multipart_generate_upload_part_presigned_url_count-count}

Uzak depolamadaki bir nesne için parça yükleme ön imzalı URL'sinin oluşturulma sayısı.

#### Etiketler {#tuist-storage-multipart-generate-upload-part-presigned-url-count-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |
| `part_number` | Yüklenen nesnenin parça numarası. |
| `upload_id` | Çok parçalı yüklemenin yükleme kimliği. |

### `tuist_storage_multipart_complete_upload_duration_milliseconds` (histogram) {#tuist_storage_multipart_complete_upload_duration_milliseconds-histogram}

Uzak depolamaya yüklemenin tamamlanma süresi (milisaniye cinsinden).

#### Etiketler {#tuist-storage-multipart-complete-upload-duration-milliseconds-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |
| `upload_id` | Çok parçalı yüklemenin yükleme kimliği. |


### `tuist_storage_multipart_complete_upload_count` (sayım) {#tuist_storage_multipart_complete_upload_count-count}

Uzak depolamaya bir yüklemenin tamamlanma toplam sayısı.

#### Etiketler {#tuist-storage-multipart-complete-upload-count-tags}

| Etiket | Açıklama |
|--- | ---- |
| `object_key` | Uzak depolamadaki nesnenin arama anahtarı. |
| `upload_id` | Çok parçalı yüklemenin yükleme kimliği. |

---

## Kimlik doğrulama ölçümleri {#authentication-metrics}

Kimlik doğrulama ile ilgili ölçümler kümesi.

### `tuist_authentication_token_refresh_error_total` (sayaç) {#tuist_authentication_token_refresh_error_total-counter}

Token yenileme hatalarının toplam sayısı.

#### Etiketler {#tuist-authentication-token-refresh-error-total-tags}

| Etiket | Açıklama |
|--- | ---- |
| `cli_version` | Hatayla karşılaşan Tuist CLI sürümü. |
| `reason` | `invalid_token_type` veya `invalid_token` gibi token yenileme hatasının nedeni. |

---

## Proje ölçümleri {#projects-metrics}

Projelerle ilgili ölçümler kümesi.

### `tuist_projects_total` (son değer) {#tuist_projects_total-last_value}

Toplam proje sayısı.

---

## Hesap ölçümleri {#accounts-metrics}

Hesaplarla (kullanıcılar ve organizasyonlar) ilgili ölçümler kümesi.

### `tuist_accounts_organizations_total` (son değer) {#tuist_accounts_organizations_total-last_value}

Toplam kuruluş sayısı.

### `tuist_accounts_users_total` (last_value) {#tuist_accounts_users_total-last_value}

Toplam kullanıcı sayısı.


## Veritabanı metrikleri {#database-metrics}

Veritabanı bağlantısıyla ilgili metrik kümesi.

Repo havuzu metrikleri dahili olarak her 100ms'de bir örneklenir ve ardından `/metrics` üzerinden Prometheus'a açılır. Aşağıdaki `last_value` metrikleri, scrape zamanındaki en son havuz durumunu gösterir. Daha aşağıdaki basınç metrikleri, bu 100ms'lik örneklerden türetilen toplamlardır; bu da, bir sonraki scrape'ten önce toparlansalar bile kısa doygunluk pencerelerinin fark edilmesini kolaylaştırır.

### `tuist_repo_pool_checkout_queue_length` (last_value) {#tuist_repo_pool_checkout_queue_length-last_value}

Bir veritabanı bağlantısına atanmak için sırada bekleyen veritabanı sorgularının sayısı.

#### Etiketler {#tuist_repo_pool_checkout_queue_length-tags}

| Etiket | Açıklama |
|--- | ---- |
| `repo` | Metriği yayımlayan depo, örneğin `postgres`, `clickhouse_read` veya `clickhouse_write`. |
| `database` | Arka plandaki veritabanı türü, örneğin `postgres` veya `clickhouse`. |

### `tuist_repo_pool_ready_conn_count` (last_value) {#tuist_repo_pool_ready_conn_count-last_value}

Bir veritabanı sorgusuna atanmaya hazır veritabanı bağlantılarının sayısı.

#### Etiketler {#tuist_repo_pool_ready_conn_count-tags}

| Etiket | Açıklama |
|--- | ---- |
| `repo` | Metriği yayımlayan depo, örneğin `postgres`, `clickhouse_read` veya `clickhouse_write`. |
| `database` | Arka plandaki veritabanı türü, örneğin `postgres` veya `clickhouse`. |

### `tuist_repo_pool_size` (last_value) {#tuist_repo_pool_size-last_value}

Havuzdaki yapılandırılmış bağlantı sayısı.

#### Etiketler {#tuist_repo_pool_size-tags}

| Etiket | Açıklama |
|--- | ---- |
| `repo` | Metriği yayımlayan depo, örneğin `postgres`, `clickhouse_read` veya `clickhouse_write`. |
| `database` | Arka plandaki veritabanı türü, örneğin `postgres` veya `clickhouse`. |

### `tuist_repo_pool_checkout_queue_total_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_total_samples_sum-sum}

Yapılan toplam repo havuzu yoklama sayısı (her yoklamada 1 artar). Meşguliyet veya açlık yüzdelerini hesaplarken bunu payda olarak kullanın: `rate(busy_samples) / rate(total_samples)` veya `rate(starved_samples) / rate(total_samples)`.

#### Etiketler {#tuist_repo_pool_checkout_queue_total_samples_sum-tags}

| Etiket | Açıklama |
|--- | ---- |
| `repo` | Metriği yayımlayan depo, örneğin `postgres`, `clickhouse_read` veya `clickhouse_write`. |
| `database` | Arka plandaki veritabanı türü, örneğin `postgres` veya `clickhouse`. |

### `tuist_repo_pool_checkout_queue_observed_sum` (sum) {#tuist_repo_pool_checkout_queue_observed_sum-sum}

Repo havuzu yoklamaları boyunca gözlemlenen kuyruğa alınmış checkout isteklerinin toplamı. Bu, yalnızca en son kuyruk uzunluğu örneğinde görünmeyebilen kısa süreli havuz çakışmalarını tespit etmek için kullanışlıdır.

#### Etiketler {#tuist_repo_pool_checkout_queue_observed_sum-tags}

| Etiket | Açıklama |
|--- | ---- |
| `repo` | Metriği yayımlayan depo, örneğin `postgres`, `clickhouse_read` veya `clickhouse_write`. |
| `database` | Arka plandaki veritabanı türü, örneğin `postgres` veya `clickhouse`. |

### `tuist_repo_pool_checkout_queue_busy_samples_sum` (toplam) {#tuist_repo_pool_checkout_queue_busy_samples_sum-sum}

En az bir veritabanı bağlantı edinme isteğinin kuyrukta beklediği depo havuzu yoklamalarının sayısı.

#### Etiketler {#tuist_repo_pool_checkout_queue_busy_samples_total-tags}

| Etiket | Açıklama |
|--- | ---- |
| `repo` | Metriği yayımlayan depo, örneğin `postgres`, `clickhouse_read` veya `clickhouse_write`. |
| `database` | Arka plandaki veritabanı türü, örneğin `postgres` veya `clickhouse`. |

### `tuist_repo_pool_checkout_queue_starved_samples_sum` (toplam) {#tuist_repo_pool_checkout_queue_starved_samples_sum-sum}

Bağlantı edinme isteklerinin kuyruğa alındığı ve hazır bağlantı bulunmadığı depo havuzu yoklamalarının sayısı. Burada sürekli bir artış olması genellikle havuzun doygunluğa ulaştığı anlamına gelir.

#### Etiketler {#tuist_repo_pool_checkout_queue_starved_samples_total-tags}

| Etiket | Açıklama |
|--- | ---- |
| `repo` | Metriği yayımlayan depo, örneğin `postgres`, `clickhouse_read` veya `clickhouse_write`. |
| `database` | Arka plandaki veritabanı türü, örneğin `postgres` veya `clickhouse`. |

### `tuist_repo_pool_db_connection_connected` (sayaç) {#tuist_repo_pool_db_connection_connected-counter}

Veritabanına kurulan bağlantıların sayısı.

### `tuist_repo_pool_db_connection_disconnected` (sayaç) {#tuist_repo_pool_db_connection_disconnected-counter}

Veritabanından bağlantısı kesilen bağlantıların sayısı.

#### Etiketler {#tuist_repo_pool_db_connection_connected_and_disconnected-tags}

| Etiket | Açıklama |
|--- | ---- |
| `tag` | Yayımlayan depoyu tanımlayan DBConnection dinleyici etiketi. |

## HTTP metrikleri {#http-metrics}

Tuist'in HTTP üzerinden diğer hizmetlerle etkileşimleriyle ilgili metrik kümesi.

### `tuist_http_request_count` (sayaç) {#tuist_http_request_count-last_value}

Giden HTTP isteklerinin sayısı.

### `tuist_http_request_duration_nanoseconds_sum` (toplam) {#tuist_http_request_duration_nanoseconds_sum-last_value}

Giden isteklerin sürelerinin toplamı (bir bağlantıya atanmak için bekledikleri süre dahil).

### `tuist_http_request_duration_nanoseconds_bucket` (dağılım) {#tuist_http_request_duration_nanoseconds_bucket-distribution}
Giden isteklerin sürelerinin dağılımı (bir bağlantıya atanmak için bekledikleri süre dahil).

### `tuist_http_queue_count` (sayaç) {#tuist_http_queue_count-counter}

Havuzdan alınan isteklerin sayısı.

### `tuist_http_queue_duration_nanoseconds_sum` (toplam) {#tuist_http_queue_duration_nanoseconds_sum-sum}

Havuzdan bir bağlantı alınması için geçen süre.

### `tuist_http_queue_idle_time_nanoseconds_sum` (toplam) {#tuist_http_queue_idle_time_nanoseconds_sum-sum}

Bir bağlantının alınmayı beklerken boşta geçtiği süre.

### `tuist_http_queue_duration_nanoseconds_bucket` (dağılım) {#tuist_http_queue_duration_nanoseconds_bucket-distribution}

Havuzdan bir bağlantı alınması için geçen süre.

### `tuist_http_queue_idle_time_nanoseconds_bucket` (dağılım) {#tuist_http_queue_idle_time_nanoseconds_bucket-distribution}

Bir bağlantının alınmayı beklerken boşta geçtiği süre.

### `tuist_http_connection_count` (sayaç) {#tuist_http_connection_count-counter}

Kurulan bağlantıların sayısı.

### `tuist_http_connection_duration_nanoseconds_sum` (toplam) {#tuist_http_connection_duration_nanoseconds_sum-sum}

Bir ana bilgisayara bağlantı kurulması için geçen süre.

### `tuist_http_connection_duration_nanoseconds_bucket` (dağılım) {#tuist_http_connection_duration_nanoseconds_bucket-distribution}

Bir ana bilgisayara bağlantı kurulması için geçen sürenin dağılımı.

### `tuist_http_send_count` (sayaç) {#tuist_http_send_count-counter}

Havuzdan bir bağlantıya atandıktan sonra gönderilen isteklerin sayısı.

### `tuist_http_send_duration_nanoseconds_sum` (toplam) {#tuist_http_send_duration_nanoseconds_sum-sum}

Havuzdan bir bağlantıya atandıktan sonra isteklerin tamamlanması için geçen süre.

### `tuist_http_send_duration_nanoseconds_bucket` (dağılım) {#tuist_http_send_duration_nanoseconds_bucket-distribution}

Havuzdan bir bağlantıya atandıktan sonra isteklerin tamamlanması için geçen sürenin dağılımı.

### `tuist_http_receive_count` (sayaç) {#tuist_http_receive_count-counter}

Gönderilen isteklerden alınan yanıtların sayısı.

### `tuist_http_receive_duration_nanoseconds_sum` (toplam) {#tuist_http_receive_duration_nanoseconds_sum-sum}

Yanıtların alınması için harcanan süre.

### `tuist_http_receive_duration_nanoseconds_bucket` (dağılım) {#tuist_http_receive_duration_nanoseconds_bucket-distribution}

Yanıtların alınması için harcanan sürenin dağılımı.

### `tuist_http_queue_available_connections` (son değer) {#tuist_http_queue_available_connections-last_value}

Kuyrukta kullanılabilir olan bağlantıların sayısı.

### `tuist_http_queue_in_use_connections` (son değer) {#tuist_http_queue_in_use_connections-last_value}

Kullanımda olan kuyruk bağlantılarının sayısı.
