---
{
  "title": "Sunucu",
  "titleTemplate": ":title · Kod · Katkıda Bulunanlar · Tuist",
  "description": "Tuist Sunucusu'na katkıda bulunun."
}
---
# Sunucu {#server}

Kaynak: [github.com/tuist/tuist/tree/main/server](https://github.com/tuist/tuist/tree/main/server)

## Ne işe yarar {#what-it-is-for}

Sunucu; kimlik doğrulama, hesaplar ve projeler, önbellek depolama, içgörüler, önizlemeler, kayıt defteri ve entegrasyonlar (GitHub, Slack ve SSO) gibi Tuist'in sunucu tarafı özelliklerini çalıştırır. Postgres ve ClickHouse kullanan bir Phoenix/Elixir uygulamasıdır.

## Nasıl katkıda bulunulur {#how-to-contribute}

Sunucuya yapılacak katkılar, CLA'nın (`server/CLA.md`).

### Yerel olarak kurulum {#set-up-locally}

```bash
cd server
mise install

# Dependencies
brew services start postgresql@16
mise run clickhouse:start

# Install dependencies + set up the database
mise run install

# Run the server
mise run dev
```

Aç `http://localhost:8080` tarayıcınızda. Geliştirme ortamında, giriş sayfası **Test kullanıcısı olarak giriş yap** hesabıyla oturum açmanızı sağlayan bir düğme içerir (`tuistrocks@tuist.dev` / `tuistrocks`).

> [!NOTE]
> Birinci taraf geliştiriciler, fnox aracılığıyla geliştirme sırlarını 1Password'tan yükler - `mise run dev` sunucuyu şuna sarar: `fnox exec` (bkz. `server/fnox.toml`). Harici katkıda bulunanların 1Password erişimine ihtiyacı yoktur; sunucu yerel olarak bu olmadan çalışır. OAuth, Stripe ve diğer üçüncü taraf entegrasyonları devre dışı bırakılır, ancak temel işlevler çalışır.

### Yerel Helm testi {#local-helm-testing}

Makinenizde tüm yığını şunu kullanarak ayağa kaldırabilirsiniz: [ ve dahil edilen mise görevleri ile başlatabilirsiniz. Bu işlem Docker imajlarını yerel olarak derler, bir kind kümesi oluşturur, chart'ı kurar ve tüm hizmetlere otomatik olarak port-forward yapar:](https://kind.sigs.k8s.io/) ve dahil edilen mise görevleri. Bu işlem Docker imajlarını yerel olarak derler, bir kind kümesi oluşturur, chart'ı kurar ve tüm hizmetlerin port yönlendirmelerini otomatik olarak yapar:

```bash
# Deploy everything (builds images from source)
mise run helm:up --license "YOUR_LICENSE_KEY"

# Include the observability stack (Grafana, Prometheus, Loki, Tempo)
mise run helm:up --license "YOUR_LICENSE_KEY" --observability

# Check status
mise run helm:status

# Tear down
mise run helm:down
```

**Ön koşullar:** `docker`, `kind`, `helm`, ve `kubectl`.

### Testler:  {#tests-and-formatting}

- Testler: `mix test`
- Biçim: `mise run format`
