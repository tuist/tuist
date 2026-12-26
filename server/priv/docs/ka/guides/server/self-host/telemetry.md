---
{
  "title": "ტელემეტრია",
  "titleTemplate": ":title | თვითჰოსტინგი | სერვერი | სახელმძღვანელოები | Tuist",
  "description": "Tuist სერვერის მონიტორინგი Prometheus-ის მეტრიკებით, OpenTelemetry-ის ტრეისებითა და ლოგების გადამისამართებით."
}
---
# ტელემეტრია {#telemetry}

Tuist უზრუნველყოფს დაკვირვებადობის სამ ურთიერთშემავსებელ სიგნალს: **მეტრიკები** (Prometheus), **ტრეისები** (OpenTelemetry) და **ლოგები** (Loki-თავსებადი). სამივე მათგანი არასავალდებულოა და შეიძლება დამოუკიდებლად ჩაირთოს.

## განაწილებული ტრეისინგი (OpenTelemetry) {#opentelemetry}

Tuist მხარს უჭერს [OpenTelemetry](https://opentelemetry.io/) განაწილებული ტრეისინგისთვის. ჩართვისას, სერვერი გამოყოფს ტრეისებს HTTP მოთხოვნებისთვის (Phoenix და Bandit), მონაცემთა ბაზის მოთხოვნებისთვის (Ecto), გამავალი HTTP გამოძახებებისთვის (Finch) და Broadway შეტყობინებების დამუშავებისთვის. ეს ტრეისები საშუალებას გაძლევთ გაიგოთ მოთხოვნის დაყოვნება, გამოავლინოთ ნელი მოთხოვნები და მიყვეთ მოთხოვნებს სერვისებს შორის.

### კონფიგურაცია {#opentelemetry-configuration}

დააყენეთ შემდეგი გარემოს ცვლადი ტრეისების ექსპორტის ჩასართავად:

| გარემოს ცვლადი | აღწერა | სავალდებულო | ნაგულისხმევი | მაგალითი |
| --- | --- | --- | --- | --- |
| `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` | OpenTelemetry Collector-ის gRPC ბოლოწერტილი (მაგ., Grafana Alloy, Jaeger ან ნებისმიერი OTLP-თავსებადი კოლექტორი) | არა | | `http://localhost:4317` |

როცა ეს ცვლადი არ არის დაყენებული, ტრეისინგი გამორთულია და არ წარმოქმნის დამატებით დატვირთვას.

### ინსტრუმენტირებული ბიბლიოთეკები {#opentelemetry-instrumented-libraries}

ტრეისინგის ჩართვისას, შემდეგი ბიბლიოთეკები ავტომატურად ინსტრუმენტირდება:

- **Bandit** -- HTTP სერვერის კავშირის სპანები
- **Phoenix** -- მოთხოვნის სიცოცხლის ციკლის სპანები (კონტროლერის მოქმედებები, LiveView)
- **Ecto** -- მონაცემთა ბაზის მოთხოვნების სპანები მოთხოვნის მეტამონაცემებით
- **Finch** -- გამავალი HTTP კლიენტის მოთხოვნების სპანები
- **Broadway** -- შეტყობინებების დამუშავების პაიპლაინის სპანები

### მაგალითი Grafana Alloy-ით {#opentelemetry-alloy-example}

თუ იყენებთ [Grafana Alloy](https://grafana.com/docs/alloy/latest/) როგორც თქვენს კოლექტორს, დააკონფიგურირეთ ის OTLP ტრეისების მისაღებად და გადაამისამართოთ ისინი თქვენს ტრეისინგის ბექენდზე (მაგ., Grafana Cloud Tempo):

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

შემდეგ დააყენეთ `TUIST_OTEL_EXPORTER_OTLP_ENDPOINT` Alloy-ის ინსტანსზე, მაგ., `http://alloy:4317`.

## ლოგების გადაგზავნა (Loki) {#log-forwarding}

Tuist-ს შეუძლია აპლიკაციის ლოგები გადაამისამართოს [Loki](https://grafana.com/oss/loki/)-თავსებად ბოლო წერტილზე. ეს საშუალებას გაძლევთ, ლოგები ცენტრალიზებული გახადოთ თქვენს მეტრიკებთან და ტრეისებთან ერთად სრული დაკვირვების სურათის მისაღებად. ლოგები იგზავნება Loki HTTP push API-ის (`/loki/api/v1/push`) საშუალებით და მოიცავს ლეიბლებს `app`-ისთვის, `env` და `level`.

### კონფიგურაცია {#log-forwarding-configuration}

| გარემოს ცვლადი | აღწერა | სავალდებულო | ნაგულისხმევი | მაგალითი |
| --- | --- | --- | --- | --- |
| `TUIST_LOKI_URL` | Loki-თავსებადი push API ბოლო წერტილის საბაზისო URL | არა | | `http://localhost:3100` |

როცა ეს ცვლადი დაყენებული არ არის, ლოგების გადაგზავნა გამორთულია.

### მაგალითი Grafana Alloy-ით {#log-forwarding-alloy-example}

Grafana Alloy-ს შეუძლია იმოქმედოს როგორც ლოკალური ლოგების რელე მისი [`loki.source.api`](https://grafana.com/docs/alloy/latest/reference/components/loki/loki.source.api/) კომპონენტი:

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

შემდეგ დააყენეთ `TUIST_LOKI_URL=http://alloy:3100`.

`TUIST_LOKI_URL` ასევე შეგიძლიათ პირდაპირ Loki-ის ინსტანსზე მიმართოთ, თუ ის push API-ს აწვდის.

## Prometheus მეტრიკები {#prometheus-metrics}

Tuist სერვერის მიერ შეგროვებული მეტრიკების მისაღებად შეგიძლიათ გამოიყენოთ [Prometheus](https://prometheus.io/) და ვიზუალიზაციის ისეთი ინსტრუმენტი, როგორიცაა [Grafana](https://grafana.com/) თქვენს საჭიროებებზე მორგებული დეშბორდის შესაქმნელად. Prometheus-ის მეტრიკები მიწოდებულია `/metrics` ბოლო წერტილზე 9091 პორტზე. Prometheus-ის [scrape_interval](https://prometheus.io/docs/introduction/first_steps/#configuring-prometheus) უნდა იყოს 10_000 წამზე ნაკლები (ვურჩევთ 30 წამს, რათა დაკვირვება მეტრიკების მიღების ხარჯებს დავაბალანსოთ).

## რეალური მომხმარებლის მონიტორინგი {#real-user-monitoring}

Tuist-ს შეუძლია მარკეტინგული საიტის, დოკუმენტაციისა და დეშბორდის ბრაუზერის წარმადობის ანგარიშგება [Grafana Faro](https://grafana.com/oss/faro/) Web SDK-ის გამოყენებით, რომელიც ჩაშენებულია მიწოდებულ JavaScript-ში. ის აღრიცხავს Core Web Vitals-ს (Largest Contentful Paint-ის ჩათვლით), დაუჭერელ შეცდომებს და გვერდის ნახვებს, და აგზავნის მათ [Faro receiver-ზე](https://grafana.com/docs/alloy/latest/reference/components/faro/faro.receiver/) რომელსაც თქვენ უშვებთ — მაგალითად, `faro.receiver` კომპონენტს Grafana Alloy-ში, რომელიც გადაგზავნის Loki-სა და Tempo-ში.

### კონფიგურაცია {#real-user-monitoring-configuration}

| გარემოს ცვლადი | აღწერა | სავალდებულო | ნაგულისხმევი | მაგალითი |
| --- | --- | --- | --- | --- |
| `TUIST_FARO_COLLECTOR_URL` | URL, რომელზეც ბრაუზერი აგზავნის Faro-ის პეილოუდებს | არა | | `/-/faro` |

> [!NOTE]
> რეალური მომხმარებლის მონიტორინგი ჩართულია მხოლოდ მაშინ, როდესაც `TUIST_FARO_COLLECTOR_URL` დაყენებულია. მის გარეშე ბრაუზერის ტელემეტრია არ გროვდება და მესამე მხარის სკრიპტი არ იტვირთება.

`/-/faro`-ის მსგავსი ერთი წყაროს გზა თავიდან გაცილებთ სხვა წყაროს მოთხოვნებს და ბრაუზერის შინაარსის უსაფრთხოების პოლიტიკას უცვლელს ტოვებს. მიუთითეთ იგი თქვენს Faro მიმღებზე ingress-ის საშუალებით.

### რა გროვდება {#real-user-monitoring-collected}

- **ვებ-ვიტალი**: LCP, CLS, INP, FCP და TTFB, ავტომატურად გროვდება ბრაუზერის მიერ
- **გვერდის ნახვები**: ჩაიწერება ჩატვირთვისას და Phoenix LiveView ნავიგაციისას
- **ხედები**: თითოეული პეილოადი შეიცავს სექციას, რომელმაც ის წარმოქმნა - `marketing`, `docs`, `dashboard`, ან `api-docs`
- **შეცდომები**: დაუჭერელი გამონაკლისები და დაუმუშავებელი promise-ების უარყოფები

### კონფიდენციალურობის ასპექტები {#real-user-monitoring-privacy}

- მომხმარებლის იდენტიფიკატორი არ ერთვის: პეილოადები არ შეიცავს მომხმარებლის ID-ს, ელ. ფოსტას ან ანგარიშს
- სესიები არ ინახება ვიზიტებს შორის, ამიტომ ბრაუზერის მეხსიერებაში არაფერი ჩაიწერება
- კონსოლის ჩაწერა გამორთულია, ამიტომ აპლიკაციის ლოგების გამოტანა არასდროს გაიგზავნება ბრაუზერიდან

## Elixir-ის მეტრიკები {#elixir-metrics}

ნაგულისხმევად, ჩვენ ვრთავთ Elixir-ის runtime-ის, BEAM-ის, Elixir-ის და ჩვენს მიერ გამოყენებული ზოგიერთი ბიბლიოთეკის მეტრიკებს. ქვემოთ მოცემულია ზოგიერთი მეტრიკა, რომლის ნახვაც შეგიძლიათ:

- [აპლიკაცია](https://hexdocs.pm/prom_ex/PromEx.Plugins.Application.html)
- [BEAM](https://hexdocs.pm/prom_ex/PromEx.Plugins.Beam.html)
- [Phoenix](https://hexdocs.pm/prom_ex/PromEx.Plugins.Phoenix.html)
- [Phoenix LiveView](https://hexdocs.pm/prom_ex/PromEx.Plugins.PhoenixLiveView.html)
- [Ecto](https://hexdocs.pm/prom_ex/PromEx.Plugins.Ecto.html)
- [Oban](https://hexdocs.pm/prom_ex/PromEx.Plugins.Oban.html)

გირჩევთ, გადაამოწმოთ ეს გვერდები, რათა გაიგოთ, რომელი მეტრიკებია ხელმისაწვდომი და როგორ გამოიყენოთ ისინი.

## გაშვებების მეტრიკები {#runs-metrics}

მეტრიკების ნაკრები, რომელიც უკავშირდება Tuist-ის გაშვებებს.

### `tuist_runs_total` (მთვლელი) {#tuist_runs_total-counter}

Tuist-ის გაშვებების საერთო რაოდენობა.

#### ტეგები {#tuist-runs-total-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `name` | გაშვებული `tuist` ბრძანების სახელი, როგორიცაა `build`, `test` და ა.შ. |
| `is_ci` | ბულევური მნიშვნელობა, რომელიც მიუთითებს, იყო თუ არა შემსრულებელი CI ან დეველოპერის მანქანა. |
| `status` | `0` `success`-ის შემთხვევაში, `1` `failure`-ის შემთხვევაში. |

### `tuist_runs_duration_milliseconds` (ჰისტოგრამა) {#tuist_runs_duration_milliseconds-histogram}

ყოველი tuist-ის გაშვების საერთო ხანგრძლივობა მილიწამებში.

#### ტეგები {#tuist-runs-duration-miliseconds-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `name` | გაშვებული `tuist` ბრძანების სახელი, როგორიცაა `build`, `test` და ა.შ. |
| `is_ci` | ბულევური მნიშვნელობა, რომელიც მიუთითებს, იყო თუ არა შემსრულებელი CI ან დეველოპერის მანქანა. |
| `status` | `0` `success`-ის შემთხვევაში, `1` `failure`-ის შემთხვევაში. |

## ქეშის მეტრიკები {#cache-metrics}

Tuist Cache-თან დაკავშირებული მეტრიკების ნაკრები.

### `tuist_cache_events_total` (counter) {#tuist_cache_events_total-counter}

ბინარული ქეშის მოვლენების საერთო რაოდენობა.

#### ტეგები {#tuist-cache-events-total-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `event_type` | შეიძლება იყოს `local_hit`, `remote_hit` ან `miss`. |

### `tuist_cache_uploads_total` (counter) {#tuist_cache_uploads_total-counter}

ბინარულ ქეშში ატვირთვების რაოდენობა.

### `tuist_cache_uploaded_bytes` (sum) {#tuist_cache_uploaded_bytes-sum}

ბინარულ ქეშში ატვირთული ბაიტების რაოდენობა.

### `tuist_cache_downloads_total` (counter) {#tuist_cache_downloads_total-counter}

ბინარული ქეშიდან ჩამოტვირთვების რაოდენობა.

### `tuist_cache_downloaded_bytes` (sum) {#tuist_cache_downloaded_bytes-sum}

ბინარული ქეშიდან ჩამოტვირთული ბაიტების რაოდენობა.

---

## Previews-ის მეტრიკები {#previews-metrics}

previews ფუნქციასთან დაკავშირებული მეტრიკების ნაკრები.

### `tuist_previews_uploads_total` (sum) {#tuist_previews_uploads_total-counter}

ატვირთული previews-ების საერთო რაოდენობა.

### `tuist_previews_downloads_total` (sum) {#tuist_previews_downloads_total-counter}

ჩამოტვირთული previews-ების საერთო რაოდენობა.

---

## საცავის მეტრიკები {#storage-metrics}

დისტანციურ საცავში (მაგ., s3) არტეფაქტების შენახვასთან დაკავშირებული მეტრიკების ნაკრები.

> [რჩევა]
> ეს მეტრიკები სასარგებლოა საცავის ოპერაციების წარმადობის გასაგებად და პოტენციური შეფერხებების გამოსავლენად.


### `tuist_storage_get_object_size_size_bytes` (histogram) {#tuist_storage_get_object_size_size_bytes-histogram}

დისტანციური საცავიდან მიღებული ობიექტის ზომა (ბაიტებში).

#### ტეგები {#tuist-storage-get-object-size-size-bytes-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |


### `tuist_storage_get_object_size_duration_miliseconds` (ჰისტოგრამა) {#tuist_storage_get_object_size_duration_miliseconds-histogram}

ობიექტის ზომის დაშორებული საცავიდან მიღების ხანგრძლივობა (მილიწამებში).

#### ტეგები {#tuist-storage-get-object-size-duration-miliseconds-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |


### `tuist_storage_get_object_size_count` (მთვლელი) {#tuist_storage_get_object_size_count-counter}

დაშორებული საცავიდან ობიექტის ზომის მიღების რაოდენობა.

#### ტეგები {#tuist-storage-get-object-size-count-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |

### `tuist_storage_delete_all_objects_duration_milliseconds` (ჰისტოგრამა) {#tuist_storage_delete_all_objects_duration_milliseconds-histogram}

დაშორებული საცავიდან ყველა ობიექტის წაშლის ხანგრძლივობა (მილიწამებში).

#### ტეგები {#tuist-storage-delete-all-objects-duration-milliseconds-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `project_slug` | ობიექტის საძიებო გასაღები დაშორებულ საცავში. |


### `tuist_storage_delete_all_objects_count` (მთვლელი) {#tuist_storage_delete_all_objects_count-counter}

დაშორებული საცავიდან პროექტის ყველა ობიექტის წაშლის რაოდენობა.

#### ტეგები {#tuist-storage-delete-all-objects-count-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `project_slug` | ობიექტის საძიებო გასაღები დაშორებულ საცავში. |


### `tuist_storage_multipart_start_upload_duration_milliseconds` (ჰისტოგრამა) {#tuist_storage_multipart_start_upload_duration_milliseconds-histogram}

დაშორებულ საცავში ატვირთვის დაწყების ხანგრძლივობა (მილიწამებში).

#### ტეგები {#tuist-storage-multipart-start-upload-duration-milliseconds-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |

### `tuist_storage_multipart_start_upload_duration_count` (მთვლელი) {#tuist_storage_multipart_start_upload_duration_count-counter}

დაშორებულ საცავში ატვირთვის დაწყების რაოდენობა.

#### ტეგები {#tuist-storage-multipart-start-upload-duration-count-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |


### `tuist_storage_get_object_as_string_duration_milliseconds` (ჰისტოგრამა) {#tuist_storage_get_object_as_string_duration_milliseconds-histogram}

დაშორებული საცავიდან ობიექტის როგორც სტრიქონის წამოღების ხანგრძლივობა (მილიწამებში).

#### ტეგები {#tuist-storage-get-object-as-string-duration-milliseconds-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |

### `tuist_storage_get_object_as_string_count` (რაოდენობა) {#tuist_storage_get_object_as_string_count-count}

დაშორებული საცავიდან ობიექტის როგორც სტრიქონის წამოღების რაოდენობა.

#### ტეგები {#tuist-storage-get-object-as-string-count-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |


### `tuist_storage_check_object_existence_duration_milliseconds` (ჰისტოგრამა) {#tuist_storage_check_object_existence_duration_milliseconds-histogram}

დაშორებულ საცავში ობიექტის არსებობის შემოწმების ხანგრძლივობა (მილიწამებში).

#### ტეგები {#tuist-storage-check-object-existence-duration-milliseconds-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |

### `tuist_storage_check_object_existence_count` (რაოდენობა) {#tuist_storage_check_object_existence_count-count}

დაშორებულ საცავში ობიექტის არსებობის შემოწმების რაოდენობა.

#### ტეგები {#tuist-storage-check-object-existence-count-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |

### `tuist_storage_generate_download_presigned_url_duration_milliseconds` (ჰისტოგრამა) {#tuist_storage_generate_download_presigned_url_duration_milliseconds-histogram}

დაშორებულ საცავში ობიექტის ჩამოტვირთვის წინასწარ ხელმოწერილი URL-ის გენერაციის ხანგრძლივობა (მილიწამებში).

#### ტეგები {#tuist-storage-generate-download-presigned-url-duration-milliseconds-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |


### `tuist_storage_generate_download_presigned_url_count` (რაოდენობა) {#tuist_storage_generate_download_presigned_url_count-count}

დაშორებულ საცავში ობიექტის ჩამოტვირთვის წინასწარ ხელმოწერილი URL-ის გენერაციის რაოდენობა.

#### ტეგები {#tuist-storage-generate-download-presigned-url-count-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |

### `tuist_storage_multipart_generate_upload_part_presigned_url_duration_milliseconds` (ჰისტოგრამა) {#tuist_storage_multipart_generate_upload_part_presigned_url_duration_milliseconds-histogram}

ტეგები

#### ტეგები {#tuist-storage-multipart-generate-upload-part-presigned-url-duration-milliseconds-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |
| `part_number` | ატვირთული ობიექტის ნაწილის ნომერი. |
| `upload_id` | მრავალნაწილიანი ატვირთვის ID. |

### `tuist_storage_multipart_generate_upload_part_presigned_url_count` (რაოდენობა) {#tuist_storage_multipart_generate_upload_part_presigned_url_count-count}

დისტანციურ საცავში ობიექტის ნაწილის ატვირთვის წინასწარ ხელმოწერილი URL-ის გენერირების რაოდენობა.

#### ტეგები {#tuist-storage-multipart-generate-upload-part-presigned-url-count-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |
| `part_number` | ატვირთული ობიექტის ნაწილის ნომერი. |
| `upload_id` | მრავალნაწილიანი ატვირთვის ID. |

### `tuist_storage_multipart_complete_upload_duration_milliseconds` (ჰისტოგრამა) {#tuist_storage_multipart_complete_upload_duration_milliseconds-histogram}

დისტანციურ საცავში ატვირთვის დასრულების ხანგრძლივობა (მილიწამებში).

#### ტეგები {#tuist-storage-multipart-complete-upload-duration-milliseconds-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |
| `upload_id` | მრავალნაწილიანი ატვირთვის ID. |


### `tuist_storage_multipart_complete_upload_count` (რაოდენობა) {#tuist_storage_multipart_complete_upload_count-count}

ატვირთვის დასრულების ჯამური რაოდენობა დისტანციურ საცავში.

#### ტეგები {#tuist-storage-multipart-complete-upload-count-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `object_key` | ობიექტის საძიებო გასაღები დისტანციურ საცავში. |
| `upload_id` | მრავალნაწილიანი ატვირთვის ID. |

---

## ავთენტიფიკაციის მეტრიკები {#authentication-metrics}

ავთენტიფიკაციასთან დაკავშირებული მეტრიკების ნაკრები.

### `tuist_authentication_token_refresh_error_total` (მთვლელი) {#tuist_authentication_token_refresh_error_total-counter}

ტოკენის განახლების შეცდომების ჯამური რაოდენობა.

#### ტეგები {#tuist-authentication-token-refresh-error-total-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `cli_version` | Tuist CLI-ის ვერსია, რომელშიც აღმოიშვა შეცდომა. |
| `reason` | ტოკენის განახლების შეცდომის მიზეზი, როგორიცაა `invalid_token_type` ან `invalid_token`. |

---

## პროექტების მეტრიკები {#projects-metrics}

პროექტებთან დაკავშირებული მეტრიკების ნაკრები.

### `tuist_projects_total` (ბოლო მნიშვნელობა) {#tuist_projects_total-last_value}

პროექტების საერთო რაოდენობა.

---

## ანგარიშების მეტრიკები {#accounts-metrics}

ანგარიშებთან (მომხმარებლები და ორგანიზაციები) დაკავშირებული მეტრიკების ნაკრები.

### `tuist_accounts_organizations_total` (last_value) {#tuist_accounts_organizations_total-last_value}

ორგანიზაციების საერთო რაოდენობა.

### `tuist_accounts_users_total` (last_value) {#tuist_accounts_users_total-last_value}

მომხმარებლების საერთო რაოდენობა.


## მონაცემთა ბაზის მეტრიკები {#database-metrics}

მონაცემთა ბაზასთან კავშირთან დაკავშირებული მეტრიკების ნაკრები.

repo პულის მეტრიკები შიდა მხრიდან იზომება ყოველ 100ms-ში და შემდეგ გადაეცემა Prometheus-ს `/metrics` ბილიკზე. ქვემოთ მოცემული `last_value` მეტრიკები აჩვენებს პულის უახლეს მდგომარეობას სკრეიპის მომენტში. დატვირთვის მეტრიკები, რომლებიც ქვემოთაა, წარმოადგენს ამ 100ms-იანი ნიმუშებისგან მიღებულ ჯამებს, რაც ამარტივებს ხანმოკლე გაჯერების ინტერვალების აღმოჩენას მაშინაც კი, თუ ისინი აღდგებიან შემდეგ სკრეიპამდე.

### `tuist_repo_pool_checkout_queue_length` (last_value) {#tuist_repo_pool_checkout_queue_length-last_value}

მონაცემთა ბაზის მოთხოვნების რაოდენობა, რომლებიც რიგში ელოდებიან მონაცემთა ბაზასთან კავშირის მინიჭებას.

#### ტეგები {#tuist_repo_pool_checkout_queue_length-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `repo` | რეპოზიტორია, რომელმაც გამოსცა მეტრიკა, მაგალითად, `postgres`, `clickhouse_read`, ან `clickhouse_write`. |
| `database` | მონაცემთა ბაზის ტიპი, მაგალითად, `postgres` ან `clickhouse`. |

### `tuist_repo_pool_ready_conn_count` (last_value) {#tuist_repo_pool_ready_conn_count-last_value}

მონაცემთა ბაზის კავშირების რაოდენობა, რომლებიც მზად არიან მოთხოვნისთვის მისანიჭებლად.

#### ტეგები {#tuist_repo_pool_ready_conn_count-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `repo` | რეპოზიტორია, რომელმაც გამოსცა მეტრიკა, მაგალითად, `postgres`, `clickhouse_read`, ან `clickhouse_write`. |
| `database` | მონაცემთა ბაზის ტიპი, მაგალითად, `postgres` ან `clickhouse`. |

### `tuist_repo_pool_size` (last_value) {#tuist_repo_pool_size-last_value}

პულში კავშირების კონფიგურირებული რაოდენობა.

#### ტეგები {#tuist_repo_pool_size-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `repo` | რეპოზიტორია, რომელმაც გამოსცა მეტრიკა, მაგალითად, `postgres`, `clickhouse_read`, ან `clickhouse_write`. |
| `database` | მონაცემთა ბაზის ტიპი, მაგალითად, `postgres` ან `clickhouse`. |

### `tuist_repo_pool_checkout_queue_total_samples_sum` (sum) {#tuist_repo_pool_checkout_queue_total_samples_sum-sum}

repo პულის გამოკითხვების საერთო რაოდენობა (იზრდება 1-ით ყოველ გამოკითხვაზე). გამოიყენეთ ეს როგორც მნიშვნელი დაკავებულობის ან რესურსების ნაკლებობის პროცენტების გამოთვლისას: `rate(busy_samples) / rate(total_samples)` ან `rate(starved_samples) / rate(total_samples)`.

#### ტეგები {#tuist_repo_pool_checkout_queue_total_samples_sum-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `repo` | რეპოზიტორია, რომელმაც გამოსცა მეტრიკა, მაგალითად, `postgres`, `clickhouse_read`, ან `clickhouse_write`. |
| `database` | მონაცემთა ბაზის ტიპი, მაგალითად, `postgres` ან `clickhouse`. |

### `tuist_repo_pool_checkout_queue_observed_sum` (sum) {#tuist_repo_pool_checkout_queue_observed_sum-sum}

რიგში მდგარი checkout მოთხოვნების ჯამი, რომლებიც დაფიქსირდა რეპოზიტორიების პულის გამოკითხვებისას. ეს სასარგებლოა პულის კონკურენციის მოკლე ნახტომების აღმოსაჩენად, რომლებიც შეიძლება არ გამოჩნდეს მხოლოდ რიგის სიგრძის უახლეს ნიმუშში.

#### ტეგები {#tuist_repo_pool_checkout_queue_observed_sum-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `repo` | რეპოზიტორია, რომელმაც გამოსცა მეტრიკა, მაგალითად, `postgres`, `clickhouse_read`, ან `clickhouse_write`. |
| `database` | მონაცემთა ბაზის ტიპი, მაგალითად, `postgres` ან `clickhouse`. |

### `tuist_repo_pool_checkout_queue_busy_samples_sum` (ჯამი) {#tuist_repo_pool_checkout_queue_busy_samples_sum-sum}

რეპოზიტორიების პულის გამოკითხვების რაოდენობა, სადაც მონაცემთა ბაზის მინიმუმ ერთი checkout მოთხოვნა რიგში ელოდა.

#### ტეგები {#tuist_repo_pool_checkout_queue_busy_samples_total-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `repo` | რეპოზიტორია, რომელმაც გამოსცა მეტრიკა, მაგალითად, `postgres`, `clickhouse_read`, ან `clickhouse_write`. |
| `database` | მონაცემთა ბაზის ტიპი, მაგალითად, `postgres` ან `clickhouse`. |

### `tuist_repo_pool_checkout_queue_starved_samples_sum` (ჯამი) {#tuist_repo_pool_checkout_queue_starved_samples_sum-sum}

რეპოზიტორიების პულის გამოკითხვების რაოდენობა, სადაც checkout მოთხოვნები რიგში იყო და მზა შეერთებები არ იყო ხელმისაწვდომი. აქ მუდმივი ზრდა ჩვეულებრივ ნიშნავს, რომ პული გადატვირთულია.

#### ტეგები {#tuist_repo_pool_checkout_queue_starved_samples_total-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `repo` | რეპოზიტორია, რომელმაც გამოსცა მეტრიკა, მაგალითად, `postgres`, `clickhouse_read`, ან `clickhouse_write`. |
| `database` | მონაცემთა ბაზის ტიპი, მაგალითად, `postgres` ან `clickhouse`. |

### `tuist_repo_pool_db_connection_connected` (მთვლელი) {#tuist_repo_pool_db_connection_connected-counter}

შეერთებების რაოდენობა, რომლებიც დამყარდა მონაცემთა ბაზასთან.

### `tuist_repo_pool_db_connection_disconnected` (მთვლელი) {#tuist_repo_pool_db_connection_disconnected-counter}

შეერთებების რაოდენობა, რომლებიც გაითიშა მონაცემთა ბაზიდან.

#### ტეგები {#tuist_repo_pool_db_connection_connected_and_disconnected-tags}

| ტეგი | აღწერა |
|--- | ---- |
| `tag` | DBConnection-ის მსმენელის ტეგი, რომელიც აიდენტიფიცირებს გამომცემ რეპოზიტორიას. |

## HTTP მეტრიკები {#http-metrics}

მეტრიკების ნაკრები, რომელიც უკავშირდება Tuist-ის ურთიერთქმედებას სხვა სერვისებთან HTTP-ის საშუალებით.

### `tuist_http_request_count` (მთვლელი) {#tuist_http_request_count-last_value}

გამავალი HTTP მოთხოვნების რაოდენობა.

### `tuist_http_request_duration_nanoseconds_sum` (ჯამი) {#tuist_http_request_duration_nanoseconds_sum-last_value}

გამავალი მოთხოვნების ხანგრძლივობის ჯამი (შეერთებისთვის მინიჭების მოლოდინში გატარებული დროის ჩათვლით).

### `tuist_http_request_duration_nanoseconds_bucket` (განაწილება) {#tuist_http_request_duration_nanoseconds_bucket-distribution}
გამავალი მოთხოვნების ხანგრძლივობის განაწილება (შეერთებისთვის მინიჭების მოლოდინში გატარებული დროის ჩათვლით).

### `tuist_http_queue_count` (მთვლელი) {#tuist_http_queue_count-counter}

პულიდან ამოღებული მოთხოვნების რაოდენობა.

### `tuist_http_queue_duration_nanoseconds_sum` (ჯამი) {#tuist_http_queue_duration_nanoseconds_sum-sum}

პულიდან კავშირის ამოღებისთვის საჭირო დრო.

### `tuist_http_queue_idle_time_nanoseconds_sum` (ჯამი) {#tuist_http_queue_idle_time_nanoseconds_sum-sum}

დრო, რომლის განმავლობაშიც კავშირი უქმად ელოდა ამოღებას.

### `tuist_http_queue_duration_nanoseconds_bucket` (განაწილება) {#tuist_http_queue_duration_nanoseconds_bucket-distribution}

პულიდან კავშირის ამოღებისთვის საჭირო დრო.

### `tuist_http_queue_idle_time_nanoseconds_bucket` (განაწილება) {#tuist_http_queue_idle_time_nanoseconds_bucket-distribution}

დრო, რომლის განმავლობაშიც კავშირი უქმად ელოდა ამოღებას.

### `tuist_http_connection_count` (მთვლელი) {#tuist_http_connection_count-counter}

დამყარებული კავშირების რაოდენობა.

### `tuist_http_connection_duration_nanoseconds_sum` (ჯამი) {#tuist_http_connection_duration_nanoseconds_sum-sum}

ჰოსტთან კავშირის დამყარებისთვის საჭირო დრო.

### `tuist_http_connection_duration_nanoseconds_bucket` (განაწილება) {#tuist_http_connection_duration_nanoseconds_bucket-distribution}

ჰოსტთან კავშირის დამყარებისთვის საჭირო დროის განაწილება.

### `tuist_http_send_count` (მთვლელი) {#tuist_http_send_count-counter}

პულიდან კავშირზე მინიჭების შემდეგ გაგზავნილი მოთხოვნების რაოდენობა.

### `tuist_http_send_duration_nanoseconds_sum` (ჯამი) {#tuist_http_send_duration_nanoseconds_sum-sum}

დრო, რომელიც სჭირდება პულიდან კავშირზე მინიჭებული მოთხოვნების დასრულებას.

### `tuist_http_send_duration_nanoseconds_bucket` (განაწილება) {#tuist_http_send_duration_nanoseconds_bucket-distribution}

დროის განაწილება, რომელიც სჭირდება პულიდან კავშირზე მინიჭებული მოთხოვნების დასრულებას.

### `tuist_http_receive_count` (მთვლელი) {#tuist_http_receive_count-counter}

გაგზავნილი მოთხოვნებიდან მიღებული პასუხების რაოდენობა.

### `tuist_http_receive_duration_nanoseconds_sum` (ჯამი) {#tuist_http_receive_duration_nanoseconds_sum-sum}

პასუხების მიღებაზე დახარჯული დრო.

### `tuist_http_receive_duration_nanoseconds_bucket` (განაწილება) {#tuist_http_receive_duration_nanoseconds_bucket-distribution}

პასუხების მიღებაზე დახარჯული დროის განაწილება.

### `tuist_http_queue_available_connections` (ბოლო მნიშვნელობა) {#tuist_http_queue_available_connections-last_value}

რიგში ხელმისაწვდომი კავშირების რაოდენობა.

### `tuist_http_queue_in_use_connections` (ბოლო მნიშვნელობა) {#tuist_http_queue_in_use_connections-last_value}

გამოყენებაში მყოფი რიგის კავშირების რაოდენობა.
