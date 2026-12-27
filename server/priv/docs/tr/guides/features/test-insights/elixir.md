---
{
  "title": "Elixir Test Insights",
  "titleTemplate": ":title · Test Insights · Özellikler · Kılavuzlar · Tuist",
  "description": "Elixir projenizin testlerini, test performansını izlemek amacıyla Tuist panosundan takip edin."
}
---
# Elixir test içgörüleri {#elixir-test-insights}

Tuist'in Hex paketi, her test çalıştırmasından sonra Elixir projenizin test sonuçlarını yükleyerek test performansını ve kararsız testleri doğrudan Tuist panosunda görmenizi sağlar.

> [!IMPORTANT]
> **Gereksinimler**
>
> - <.localized_link href="/guides/get-started/elixir-project">Elixir ile başlayın</.localized_link> kılavuzunu tamamlayın.

## Test çalıştırmalarınızı raporlayın {#report-your-test-runs}

Paylaşılan kurulum test entegrasyonunu yükler. Aynı argümanlar, çıktı ve çıkış kodu ile `mix test` kullanmaya devam edin:

```bash
mix test test/my_app_test.exs:12 --trace
```

Tuist, çalıştırma bittiğinde raporu gönderir; ek bir test takma adına gerek yoktur.

Test içgörülerinize Tuist panosundan erişebilir ve zaman içinde nasıl geliştiğini görebilirsiniz:

![Bir Phoenix uygulamasının test panosu](/images/guides/features/elixir/tests-dashboard.png)

## Neler takip edilir {#what-is-tracked}

Paket, ExUnit'den aşağıdakiler dahil sonuçları toplar:
- Her bir testin geçme/kalma durumu ve süresi
- Her testin ait olduğu modül ve `describe` bloğu
- Her hatanın mesajı ve konumu
- Çalıştırmalar arası kararsız test tespiti
- Dal ve işleme; sürekli entegrasyonda ise sağlayıcı ve çalıştırma
- Sürekli entegrasyonda, [Git geçmişi](#git-history) checkout'un

Doctest'ler diğer testler gibi raporlanır. `--cover` ile çalıştırmanın satır kapsama oranı da yüklenir: bkz. <.localized_link href="/guides/features/test-code-coverage/elixir">Elixir kod kapsama</.localized_link>.

> [!NOTE]
> Paket, zaten kullandığınız formatlayıcıların yanına eklediği bir ExUnit formatlayıcı aracılığıyla raporlama yapar. Komut satırında `--formatter` belirtirseniz, Mix tüm listeyi değiştirir, bu nedenle çalıştırma raporlanmaz ve görev sizi bu konuda uyarır.

### Git geçmişi {#git-history}

Sürekli entegrasyonda paket, checkout'un işleme geçmişini de yükler: işleme SHA'ları, bunların üst işlemeleri, işleme tarihleri ve çalıştırmanın ile pull request'inin temel dalının bulunduğu dallar. Hiçbir dosya içeriği, işleme mesajı veya yazar yüklenmez. Bu, Tuist'e hangi işlemelerin varsayılan dalınıza geldiğini, örneğin bir birleştirme kuyruğunun test ettiklerini söyler. Paket, checkout'un zaten sahip olduğu geçmişi okur ve checkout temel dala sahip olmadığında, uzak depodan en son işlemesini (`git ls-remote`) ister. Kod kapsama (`--cover`) dışında geçmişi çekmez. Kod kapsama ile birlikte, dosya içerikleri olmadan sığ bir checkout derinleştirilir; böylece pull request'in nereden dallandığı bulunur ve sürekli entegrasyonda Tuist'in zaten sahip olduğu işlemelere ulaşılır, bu sayede bir işleme hiçbir zaman üzerinde durduğu üst işleme olmadan yüklenmez.

| Değişken | Etki |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | Herhangi bir Git geçmişi okumaz veya yüklemez. |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | Uzak depo ile iletişime geçmeden yalnızca checkout'u okur. |
| `TUIST_GIT_BRANCH=<branch>` | Çalıştırmanın dalını, CI sağlayıcısının ve checkout'un belirlediği dalın önüne geçirir. Tuist'in tanımadığı ve bir dal yerine doğrudan işleme çeken CI sistemlerinde, aksi takdirde dal bilgisi olmayan çalıştırmalar için bunu ayarlayın. |

## Sorun giderme {#troubleshooting}

Raporlama, testlerinizin sonucunu asla değiştirmez: rapor gönderilemezse, çalıştırma normalde çıkacağı gibi çıkar ve hiçbir şey yazdırılmaz. Raporun neden gönderilmediğini görmek için `TUIST_DEBUG=1` ayarlayın.:

```bash
TUIST_DEBUG=1 mix test
```
