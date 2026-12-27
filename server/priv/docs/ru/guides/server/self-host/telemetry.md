---
{
  "title": "Телеметрия",
  "titleTemplate": ":title | Самостоятельное хостирование | Сервер | Руководства | Tuist",
  "description": "Мониторинг сервера Tuist с помощью метрик Prometheus, трассировки OpenTelemetry и пересылки логов."
}
---
# Телеметрия {#telemetry}

Tuist предоставляет три взаимодополняющих сигнала наблюдаемости: **метрики** (Prometheus), **трейсы** (OpenTelemetry) и **логи** (совместимые с Loki). Все три опциональны и могут включаться независимо.

## Распределенная трассировка (OpenTelemetry) {#opentelemetry}

Tuist поддерживает [OpenTelemetry](https://opentelemetry.io/) для распределенной трассировки. При включении сервер генерирует трейсы для HTTP-запросов (Phoenix и Bandit), запросов к базе данных (Ecto), исходящих HTTP-вызовов (Finch) и обработки сообщений Broadway. Эти трейсы позволяют анализировать задержки запросов, выявлять медленные запросы и отслеживать прохождение запросов между сервисами.

### Конфигурация {#opentelemetry-configuration}

Установите следующую переменную окружения для включения экспорта трейсов:

| Переменная окружения | Описание | Обязательно | По умолчанию | Пример |
| --- | --- | --- | --- | --- |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | gRPC-эндпоинт OpenTelemetry Collector (например, Grafana Alloy, Jaeger или любой OTLP-совместимый коллектор) | Нет | | `http://localhost:4317` |

Если эта переменная не задана, трассировка отключена и не создает дополнительной нагрузки.

### Инструментируемые библиотеки {#opentelemetry-instrumented-libraries}

Следующие библиотеки автоматически инструментируются при включении трассировки:

- **Bandit** -- спаны соединений HTTP-сервера
- **Phoenix** -- спаны жизненного цикла запроса (действия контроллеров, LiveView)
- **Ecto** -- спаны запросов к базе данных с метаданными запросов
- **Finch** -- спаны исходящих запросов HTTP-клиента
- **Broadway** -- спаны конвейера обработки сообщений

### Пример настройки с Grafana Alloy {#opentelemetry-alloy-example}

Если вы используете [Grafana Alloy](https://grafana.com/docs/alloy/latest/) в качестве коллектора, настройте его на прием OTLP-трейсов и их пересылку в ваш бэкенд трассировки (например, Grafana Cloud Tempo):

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

Затем установите для `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` значение, указывающее на экземпляр Alloy, например `http://alloy:4317`.

## Пересылка логов (Loki) {#log-forwarding}

Tuist может пересылать логи приложения в [Loki](https://grafana.com/oss/loki/)-совместимую конечную точку. Это позволяет централизовать логи вместе с метриками и трейсами для полной картины наблюдаемости. Логи отправляются через Loki HTTP push API (`/loki/api/v1/push`) и включают метки для `app`, `env` и `level`.

### Конфигурация {#log-forwarding-configuration}

| Переменная окружения | Описание | Обязательно | По умолчанию | Пример |
| --- | --- | --- | --- | --- |
| `TUIST_LOKI_URL` | Базовый URL конечной точки push API, совместимой с Loki | Нет | | `http://localhost:3100` |

Если эта переменная не задана, пересылка логов отключена.

### Пример настройки с Grafana Alloy {#log-forwarding-alloy-example}

Grafana Alloy может выступать в роли локального ретранслятора логов, используя свой [`loki.source.api`](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.source.api/) компонент:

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

Затем установите `TUIST_LOKI_URL=http://alloy:3100`.

Вы также можете направить `TUIST_LOKI_URL` непосредственно на экземпляр Loki, если он предоставляет push API.

## Метрики Prometheus {#prometheus-metrics}

Вы можете импортировать метрики, собираемые сервером Tuist, с помощью [Prometheus](https://prometheus.io/) и инструмента визуализации, такого как [Grafana](https://grafana.com/) для создания пользовательского дашборда, адаптированного под ваши задачи. Метрики Prometheus отдаются через конечную точку `/metrics` на порту 9091. Параметр Prometheus [scrape_interval](https://prometheus.io/docs/introduction/first_steps/#configuring-prometheus) должен быть установлен менее 10_000 секунд (мы рекомендуем 30 секунд для баланса между наблюдаемостью и затратами на импорт метрик).

## Мониторинг реальных пользователей {#real-user-monitoring}

Tuist может отслеживать производительность браузера на маркетинговом сайте, в документации и дашборде с помощью [Grafana Faro](https://grafana.com/oss/faro/) Web SDK, который встроен в отдаваемый JavaScript. Он собирает Core Web Vitals (включая Largest Contentful Paint), необработанные ошибки и просмотры страниц, и отправляет их в [приемник Faro](https://grafana.com/docs/alloy/latest/reference/components/faro/faro.receiver/) который вы запустили - например, компонент `faro.receiver` в Grafana Alloy, который перенаправляет данные в Loki и Tempo.

### Конфигурация {#real-user-monitoring-configuration}

| Переменная окружения | Описание | Обязательно | По умолчанию | Пример |
| --- | --- | --- | --- | --- |
| `TUIST_FARO_COLLECTOR_URL` | URL, на который браузер отправляет полезные нагрузки Faro | Нет | | `/-/faro` |

> [!NOTE]
> Мониторинг реальных пользователей включен только при наличии переменной `TUIST_FARO_COLLECTOR_URL`. Без нее телеметрия браузера не собирается, а сторонние скрипты не загружаются.

Путь в пределах одного домена, например `/-/faro`, позволяет избежать кросс-доменных запросов и не требует изменения политики безопасности контента браузера. Направьте его на ваш приемник Faro через ingress.

### Что собирается {#real-user-monitoring-collected}

- **Web Vitals**: LCP, CLS, INP, FCP и TTFB, автоматически собираемые браузером
- **Просмотры страниц**: записываются при загрузке и навигации Phoenix LiveView
- **Представления**: каждый пейлоад содержит раздел, который его сформировал: `marketing`, `docs`, `dashboard` или `api-docs`
- **Ошибки**: неперехваченные исключения и необработанные отклонения промисов

### Вопросы конфиденциальности {#real-user-monitoring-privacy}

- Идентификатор пользователя не передается: пейлоады не содержат ID пользователя, email или данных аккаунта
- Сессии не сохраняются между посещениями, поэтому в хранилище браузера ничего не записывается
- Перехват консоли отключен, поэтому вывод логов приложения никогда не отправляется из браузера

## Метрики Elixir {#elixir-metrics}

По умолчанию мы включаем метрики среды выполнения Elixir, BEAM, самого Elixir и некоторых используемых библиотек. Вот некоторые из метрик, которые вы можете увидеть:

- [Приложение](https://hexdocs.pm/prom_ex/PromEx.Plugins.Application.html)
- [BEAM](https://hexdocs.pm/prom_ex/PromEx.Plugins.Beam.html)
- [Phoenix](https://hexdocs.pm/prom_ex/PromEx.Plugins.Phoenix.html)
- [Phoenix LiveView](https://hexdocs.pm/prom_ex/PromEx.Plugins.PhoenixLiveView.html)
- [Ecto](https://hexdocs.pm/prom_ex/PromEx.Plugins.Ecto.html)
- [Oban](https://hexdocs.pm/prom_ex/PromEx.Plugins.Oban.html)

Рекомендуем изучить эти страницы, чтобы узнать, какие метрики доступны и как их использовать.

## Метрики запусков {#runs-metrics}

Набор метрик, связанных с запусками Tuist.

### `tuist_runs_total` (счетчик) {#tuist_runs_total-counter}

Общее количество запусков Tuist.

#### Теги {#tuist-runs-total-tags}

| Тег | Описание |
|--- | ---- |
| `name` | Имя выполненной команды `tuist`, например `build`, `test` и т. д. |
| `is_ci` | Логическое значение, указывающее, выполнялся ли запуск на CI или на машине разработчика. |
| `status` | `0` в случае `success`, `1` в случае `failure`. |

### `tuist_runs_duration_milliseconds` (гистограмма) {#tuist_runs_duration_milliseconds-histogram}

Общая продолжительность каждого запуска tuist в миллисекундах.

#### Теги {#tuist-runs-duration-miliseconds-tags}

| Тег | Описание |
|--- | ---- |
| `name` | Имя выполненной команды `tuist`, например `build`, `test` и т. д. |
| `is_ci` | Логическое значение, указывающее, выполнялся ли запуск на CI или на машине разработчика. |
| `status` | `0` в случае `success`, `1` в случае `failure`. |

## Метрики кэша {#cache-metrics}

Набор метрик, связанных с кэшем Tuist.

### `tuist_cache_events_total` (счетчик) {#tuist_cache_events_total-counter}

Общее количество событий бинарного кэша.

#### Теги {#tuist-cache-events-total-tags}

| Тег | Описание |
|--- | ---- |
| `event_type` | Может принимать значение `local_hit`, `remote_hit` или `miss`. |

### `tuist_cache_uploads_total` (счетчик) {#tuist_cache_uploads_total-counter}

Количество загрузок в бинарный кэш.

### `tuist_cache_uploaded_bytes` (сумма) {#tuist_cache_uploaded_bytes-sum}

Количество байт, загруженных в бинарный кэш.

### `tuist_cache_downloads_total` (счетчик) {#tuist_cache_downloads_total-counter}

Количество загрузок из бинарного кэша.

### `tuist_cache_downloaded_bytes` (сумма) {#tuist_cache_downloaded_bytes-sum}

Количество байт, скачанных из бинарного кэша.

---

## Метрики Previews {#previews-metrics}

Набор метрик, связанных с функцией Previews.

### `tuist_previews_uploads_total` (сумма) {#tuist_previews_uploads_total-counter}

Общее количество загруженных превью.

### `tuist_previews_downloads_total` (сумма) {#tuist_previews_downloads_total-counter}

Общее количество скачанных превью.

---

## Метрики хранилища {#storage-metrics}

Набор метрик, связанных с хранением артефактов в удаленном хранилище (например, s3).

> [СОВЕТ]
> Эти метрики полезны для понимания производительности операций с хранилищем и выявления потенциальных узких мест.


### `tuist_storage_get_object_size_size_bytes` (гистограмма) {#tuist_storage_get_object_size_size_bytes-histogram}

Размер (в байтах) объекта, полученного из удаленного хранилища.

#### Теги {#tuist-storage-get-object-size-size-bytes-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |


### `tuist_storage_get_object_size_duration_miliseconds` (гистограмма) {#tuist_storage_get_object_size_duration_miliseconds-histogram}

Время (в миллисекундах) получения размера объекта из удаленного хранилища.

#### Теги {#tuist-storage-get-object-size-duration-miliseconds-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |


### `tuist_storage_get_object_size_count` (счетчик) {#tuist_storage_get_object_size_count-counter}

Количество запросов на получение размера объекта из удаленного хранилища.

#### Теги {#tuist-storage-get-object-size-count-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |

### `tuist_storage_delete_all_objects_duration_milliseconds` (гистограмма) {#tuist_storage_delete_all_objects_duration_milliseconds-histogram}

Время (в миллисекундах) удаления всех объектов из удаленного хранилища.

#### Теги {#tuist-storage-delete-all-objects-duration-milliseconds-tags}

| Тег | Описание |
|--- | ---- |
| `project_slug` | Ключ поиска объекта в удаленном хранилище. |


### `tuist_storage_delete_all_objects_count` (счетчик) {#tuist_storage_delete_all_objects_count-counter}

Количество операций удаления всех объектов проекта из удаленного хранилища.

#### Теги {#tuist-storage-delete-all-objects-count-tags}

| Тег | Описание |
|--- | ---- |
| `project_slug` | Ключ поиска объекта в удаленном хранилище. |


### `tuist_storage_multipart_start_upload_duration_milliseconds` (гистограмма) {#tuist_storage_multipart_start_upload_duration_milliseconds-histogram}

Время (в миллисекундах) начала загрузки в удаленное хранилище.

#### Теги {#tuist-storage-multipart-start-upload-duration-milliseconds-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |

### `tuist_storage_multipart_start_upload_duration_count` (счетчик) {#tuist_storage_multipart_start_upload_duration_count-counter}

Количество операций начала загрузки в удаленное хранилище.

#### Теги {#tuist-storage-multipart-start-upload-duration-count-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |


### `tuist_storage_get_object_as_string_duration_milliseconds` (гистограмма) {#tuist_storage_get_object_as_string_duration_milliseconds-histogram}

Время (в миллисекундах) получения объекта в виде строки из удаленного хранилища.

#### Теги {#tuist-storage-get-object-as-string-duration-milliseconds-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |

### `tuist_storage_get_object_as_string_count` (count) {#tuist_storage_get_object_as_string_count-count}

Количество раз, когда объект был получен в виде строки из удаленного хранилища.

#### Теги {#tuist-storage-get-object-as-string-count-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |


### `tuist_storage_check_object_existence_duration_milliseconds` (histogram) {#tuist_storage_check_object_existence_duration_milliseconds-histogram}

Длительность (в миллисекундах) проверки наличия объекта в удаленном хранилище.

#### Теги {#tuist-storage-check-object-existence-duration-milliseconds-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |

### `tuist_storage_check_object_existence_count` (count) {#tuist_storage_check_object_existence_count-count}

Количество раз, когда проверялось наличие объекта в удаленном хранилище.

#### Теги {#tuist-storage-check-object-existence-count-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |

### `tuist_storage_generate_download_presigned_url_duration_milliseconds` (histogram) {#tuist_storage_generate_download_presigned_url_duration_milliseconds-histogram}

Длительность (в миллисекундах) генерации предварительно подписанного URL для скачивания объекта из удаленного хранилища.

#### Теги {#tuist-storage-generate-download-presigned-url-duration-milliseconds-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |


### `tuist_storage_generate_download_presigned_url_count` (count) {#tuist_storage_generate_download_presigned_url_count-count}

Количество раз, когда был сгенерирован предварительно подписанный URL для скачивания объекта из удаленного хранилища.

#### Теги {#tuist-storage-generate-download-presigned-url-count-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |

### `tuist_storage_multipart_generate_upload_part_presigned_url_duration_milliseconds` (histogram) {#tuist_storage_multipart_generate_upload_part_presigned_url_duration_milliseconds-histogram}

Длительность (в миллисекундах) генерации предварительно подписанного URL для загрузки части объекта в удаленное хранилище.

#### Теги {#tuist-storage-multipart-generate-upload-part-presigned-url-duration-milliseconds-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |
| `part_number` | Номер части загружаемого объекта. |
| `upload_id` | Идентификатор многокомпонентной загрузки. |

### `tuist_storage_multipart_generate_upload_part_presigned_url_count` (счетчик) {#tuist_storage_multipart_generate_upload_part_presigned_url_count-count}

Количество раз, когда был сгенерирован предварительно подписанный URL-адрес для загрузки части объекта в удаленном хранилище.

#### Теги {#tuist-storage-multipart-generate-upload-part-presigned-url-count-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |
| `part_number` | Номер части загружаемого объекта. |
| `upload_id` | Идентификатор многокомпонентной загрузки. |

### `tuist_storage_multipart_complete_upload_duration_milliseconds` (гистограмма) {#tuist_storage_multipart_complete_upload_duration_milliseconds-histogram}

Продолжительность (в миллисекундах) завершения загрузки в удаленное хранилище.

#### Теги {#tuist-storage-multipart-complete-upload-duration-milliseconds-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |
| `upload_id` | Идентификатор многокомпонентной загрузки. |


### `tuist_storage_multipart_complete_upload_count` (счетчик) {#tuist_storage_multipart_complete_upload_count-count}

Общее количество завершений загрузки в удаленное хранилище.

#### Теги {#tuist-storage-multipart-complete-upload-count-tags}

| Тег | Описание |
|--- | ---- |
| `object_key` | Ключ поиска объекта в удаленном хранилище. |
| `upload_id` | Идентификатор многокомпонентной загрузки. |

---

## Метрики аутентификации {#authentication-metrics}

Набор метрик, связанных с аутентификацией.

### `tuist_authentication_token_refresh_error_total` (счетчик) {#tuist_authentication_token_refresh_error_total-counter}

Общее количество ошибок обновления токена.

#### Теги {#tuist-authentication-token-refresh-error-total-tags}

| Тег | Описание |
|--- | ---- |
| `cli_version` | Версия Tuist CLI, в которой произошла ошибка. |
| `reason` | Причина ошибки обновления токена, например `invalid_token_type` или `invalid_token`. |

---

## Метрики проектов {#projects-metrics}

Набор метрик, связанных с проектами.

### `tuist_projects_total` (последнее значение) {#tuist_projects_total-last_value}

Общее количество проектов.

---

## Метрики аккаунтов {#accounts-metrics}

Набор метрик, связанных с аккаунтами (пользователями и организациями).

### `tuist_accounts_organizations_total` (последнее значение) {#tuist_accounts_organizations_total-last_value}

Общее количество организаций.

### `tuist_accounts_users_total` (last_value) {#tuist_accounts_users_total-last_value}

Общее количество пользователей.


## Метрики базы данных {#database-metrics}

Набор метрик, связанных с подключением к базе данных.

Метрики пула репозиториев измеряются внутренне каждые 100 мс, а затем экспортируются в Prometheus по пути `/metrics`. Метрики `last_value` ниже показывают текущее состояние пула на момент сбора. Метрики нагрузки далее представляют собой суммы, вычисленные на основе этих 100-мс замеров, что позволяет легче замечать короткие периоды насыщения, даже если состояние нормализуется до следующего сбора.

### `tuist_repo_pool_checkout_queue_length` (last_value) {#tuist_repo_pool_checkout_queue_length-last_value}

Количество запросов к базе данных, находящихся в очереди в ожидании выделения соединения с базой данных.

#### Теги {#tuist_repo_pool_checkout_queue_length-tags}

| Тег | Описание |
|--- | ---- |
| `repo` | Репозиторий, сгенерировавший метрику, например, `postgres`, `clickhouse_read` или `clickhouse_write`. |
| `database` | Тип базовой базы данных, например, `postgres` или `clickhouse`. |

### `tuist_repo_pool_ready_conn_count` (last_value) {#tuist_repo_pool_ready_conn_count-last_value}

Количество соединений с базой данных, готовых к выполнению запроса.

#### Теги {#tuist_repo_pool_ready_conn_count-tags}

| Тег | Описание |
|--- | ---- |
| `repo` | Репозиторий, сгенерировавший метрику, например, `postgres`, `clickhouse_read` или `clickhouse_write`. |
| `database` | Тип базовой базы данных, например, `postgres` или `clickhouse`. |

### `tuist_repo_pool_size` (last_value) {#tuist_repo_pool_size-last_value}

Настроенное количество соединений в пуле.

#### Теги {#tuist_repo_pool_size-tags}

| Тег | Описание |
|--- | ---- |
| `repo` | Репозиторий, сгенерировавший метрику, например, `postgres`, `clickhouse_read` или `clickhouse_write`. |
| `database` | Тип базовой базы данных, например, `postgres` или `clickhouse`. |

### `tuist_repo_pool_checkout_queue_total_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_total_samples_sum-sum}

Общее количество опросов пула репозиториев (увеличивается на 1 при каждом опросе). Используйте это значение как знаменатель при вычислении процента занятости или нехватки соединений: `rate(busy_samples) / rate(total_samples)` или `rate(starved_samples) / rate(total_samples)`.

#### Теги {#tuist_repo_pool_checkout_queue_total_samples_sum-tags}

| Тег | Описание |
|--- | ---- |
| `repo` | Репозиторий, сгенерировавший метрику, например, `postgres`, `clickhouse_read` или `clickhouse_write`. |
| `database` | Тип базовой базы данных, например, `postgres` или `clickhouse`. |

### `tuist_repo_pool_checkout_queue_observed_sum` (sum) {#tuist_repo_pool_checkout_queue_observed_sum-sum}

Сумма запросов на выделение соединения, накопленных в очереди по результатам опросов пула репозиториев. Это полезно для обнаружения кратковременных всплесков конкуренции за ресурсы пула, которые могут быть незаметны, если смотреть только на последнее значение длины очереди.

#### Теги {#tuist_repo_pool_checkout_queue_observed_sum-tags}

| Тег | Описание |
|--- | ---- |
| `repo` | Репозиторий, сгенерировавший метрику, например, `postgres`, `clickhouse_read` или `clickhouse_write`. |
| `database` | Тип базовой базы данных, например, `postgres` или `clickhouse`. |

### `tuist_repo_pool_checkout_queue_busy_samples_sum` (сумма) {#tuist_repo_pool_checkout_queue_busy_samples_sum-sum}

Количество опросов пула репозиториев, при которых хотя бы один запрос на выделение соединения с базой данных ожидал в очереди.

#### Теги {#tuist_repo_pool_checkout_queue_busy_samples_total-tags}

| Тег | Описание |
|--- | ---- |
| `repo` | Репозиторий, сгенерировавший метрику, например, `postgres`, `clickhouse_read` или `clickhouse_write`. |
| `database` | Тип базовой базы данных, например, `postgres` или `clickhouse`. |

### `tuist_repo_pool_checkout_queue_starved_samples_sum` (сумма) {#tuist_repo_pool_checkout_queue_starved_samples_sum-sum}

Количество опросов пула репозиториев, при которых запросы на выделение соединения ставились в очередь, а готовых соединений не было. Устойчивый рост этого показателя обычно означает, что пул исчерпан.

#### Теги {#tuist_repo_pool_checkout_queue_starved_samples_total-tags}

| Тег | Описание |
|--- | ---- |
| `repo` | Репозиторий, сгенерировавший метрику, например, `postgres`, `clickhouse_read` или `clickhouse_write`. |
| `database` | Тип базовой базы данных, например, `postgres` или `clickhouse`. |

### `tuist_repo_pool_db_connection_connected` (счетчик) {#tuist_repo_pool_db_connection_connected-counter}

Количество соединений, установленных с базой данных.

### `tuist_repo_pool_db_connection_disconnected` (счетчик) {#tuist_repo_pool_db_connection_disconnected-counter}

Количество соединений, отключенных от базы данных.

#### Теги {#tuist_repo_pool_db_connection_connected_and_disconnected-tags}

| Тег | Описание |
|--- | ---- |
| `tag` | Тег слушателя DBConnection, идентифицирующий репозиторий-источник. |

## HTTP-метрики {#http-metrics}

Набор метрик, связанных с взаимодействием Tuist с другими сервисами по HTTP.

### `tuist_http_request_count` (счетчик) {#tuist_http_request_count-last_value}

Количество исходящих HTTP-запросов.

### `tuist_http_request_duration_nanoseconds_sum` (сумма) {#tuist_http_request_duration_nanoseconds_sum-last_value}

Сумма длительности исходящих запросов (включая время ожидания назначения соединения).

### `tuist_http_request_duration_nanoseconds_bucket` (распределение) {#tuist_http_request_duration_nanoseconds_bucket-distribution}
Распределение длительности исходящих запросов (включая время ожидания назначения соединения).

### `tuist_http_queue_count` (счетчик) {#tuist_http_queue_count-counter}

Количество запросов, полученных из пула.

### `tuist_http_queue_duration_nanoseconds_sum` (сумма) {#tuist_http_queue_duration_nanoseconds_sum-sum}

Время, необходимое для получения соединения из пула.

### `tuist_http_queue_idle_time_nanoseconds_sum` (сумма) {#tuist_http_queue_idle_time_nanoseconds_sum-sum}

Время, в течение которого соединение простаивало в ожидании получения.

### `tuist_http_queue_duration_nanoseconds_bucket` (распределение) {#tuist_http_queue_duration_nanoseconds_bucket-distribution}

Время, необходимое для получения соединения из пула.

### `tuist_http_queue_idle_time_nanoseconds_bucket` (распределение) {#tuist_http_queue_idle_time_nanoseconds_bucket-distribution}

Время, в течение которого соединение простаивало в ожидании получения.

### `tuist_http_connection_count` (счетчик) {#tuist_http_connection_count-counter}

Количество установленных соединений.

### `tuist_http_connection_duration_nanoseconds_sum` (сумма) {#tuist_http_connection_duration_nanoseconds_sum-sum}

Время, необходимое для установки соединения с хостом.

### `tuist_http_connection_duration_nanoseconds_bucket` (распределение) {#tuist_http_connection_duration_nanoseconds_bucket-distribution}

Распределение времени, необходимого для установки соединения с хостом.

### `tuist_http_send_count` (счетчик) {#tuist_http_send_count-counter}

Количество запросов, отправленных после выделения соединения из пула.

### `tuist_http_send_duration_nanoseconds_sum` (сумма) {#tuist_http_send_duration_nanoseconds_sum-sum}

Время, необходимое для завершения запросов после выделения соединения из пула.

### `tuist_http_send_duration_nanoseconds_bucket` (распределение) {#tuist_http_send_duration_nanoseconds_bucket-distribution}

Распределение времени, необходимого для завершения запросов после выделения соединения из пула.

### `tuist_http_receive_count` (счетчик) {#tuist_http_receive_count-counter}

Количество ответов, полученных на отправленные запросы.

### `tuist_http_receive_duration_nanoseconds_sum` (сумма) {#tuist_http_receive_duration_nanoseconds_sum-sum}

Время, затраченное на получение ответов.

### `tuist_http_receive_duration_nanoseconds_bucket` (распределение) {#tuist_http_receive_duration_nanoseconds_bucket-distribution}

Распределение времени, затраченного на получение ответов.

### `tuist_http_queue_available_connections` (последнее значение) {#tuist_http_queue_available_connections-last_value}

Количество соединений, доступных в очереди.

### `tuist_http_queue_in_use_connections` (последнее значение) {#tuist_http_queue_in_use_connections-last_value}

Количество используемых соединений в очереди.
