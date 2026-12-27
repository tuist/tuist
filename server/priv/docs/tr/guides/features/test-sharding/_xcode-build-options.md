### Derleme seçenekleri {#build-options}

| Bayrak | Ortam değişkeni | Açıklama |
|------|---------------------|-------------|
| `--shard-max <N>` | `TUIST_TEST_SHARD_MAX` | Maksimum parça sayısı. Parça sayısını sınırlamak için `--shard-max-duration` ile birlikte kullanılır |
| `--shard-min <N>` | `TUIST_TEST_SHARD_MIN` | Minimum parça sayısı |
| `--shard-total <N>` | `TUIST_TEST_SHARD_TOTAL` | Tam parça sayısı (`--shard-min` ile karşılıklı olarak birbirini dışlar/`--shard-max`). Suite granularity ile son parça hepsini kapsayan parçadır |
| `--shard-max-duration <MS>` | `TUIST_TEST_SHARD_MAX_DURATION` | Parça başına milisaniye cinsinden hedef maksimum süre |
| `--shard-granularity <LEVEL>` | `TUIST_TEST_SHARD_GRANULARITY` | `module` (varsayılan) tüm test modüllerini parçalar arasında dağıtır; `suite` daha ince ayrıntılı dengeleme için tek tek test sınıflarını dağıtır |
| `--shard-reference <REF>` | `TUIST_SHARD_REFERENCE` | Parça planı için benzersiz tanımlayıcı (desteklenen CI sağlayıcılarında otomatik olarak türetilir) |
| `--shard-archive-path <PATH>` | `TUIST_TEST_SHARD_ARCHIVE_PATH` | Tuist'in test ürünlerini uzak depolamaya yüklemek yerine optimize edilmiş parça arşivini yazdığı yol |
