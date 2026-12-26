## tuist share ile track'ler {#share-tracks}

`tuist share` ile yayın yapan iş akışları için, bir track seçmek üzere `--track` kullanın:

```bash
tuist share App --track beta
tuist share App --track nightly
```

## Sürüm notları {#release-notes}

Ortam grupları için track'leri ve tek bir derlemenin amacını belirtmek için sürüm notlarını kullanın:

```bash
tuist share App --track QA --release-notes "Fix sign-in and improve the checkout flow"
```

`App` yerine uygulama adınızı, uygulama dosyası yolunu veya çalıştırılabilir dağıtımınızı ve onun `--executable` seçeneğini yazın. Sürüm notları, 10.000 karaktere kadar isteğe bağlı düz metindir. İlk boş olmayan satır, önizleme listelerinde tek satırlık bir özet olarak görünür; böylece derleme numaraları ve diğer tanımlayıcı bilgiler bir bakışta görülebilir. Uzun satırlar kesilir; tam notlar ayrıntı sayfalarında görünür. Arama, özetde gösterilmeyen satırlar da dahil olmak üzere görünen adlarda ve tam sürüm notlarında eşleşir. Çok satırlı notlar desteklenir, örneğin `--release-notes "$(< release-notes.txt)"`. Bu notlar uygulamanın görünen adını veya track'ini değiştirmez.

### Uyumluluk {#preview-metadata-compatibility}

Sürüm notları, bir derlemenin hangi önizlemeye ait olduğunu değiştirmez. Bir önizlemenin aldığı ilk notlar saklanır: sonraki bir yükleme, notu olmayan bir önizlemeye not ekleyebilir ancak mevcut notların üzerine yazamaz veya onları temizleyemez. Sürüm notları var olmadan önce yüklenen önizlemeler, onlar olmadan da geçerli kalır.

Kendi sunucusunda barındırılan dağıtımlar, sürüm notlarını ve track filtrelemeyi destekleyen bir sunucu sürümüne ve güncel bir istemciye ihtiyaç duyar. Eski sunucular notları yok sayar. Liste uç noktalarının track ve arama filtreleri için bakın: [API referansı](https://tuist.dev/api/docs).

## Pull/merge request yorumları {#pullmerge-request-comments}

> [!WARNING]
> **Git forge entegrasyonu gerekli**
>
> Otomatik pull/merge request yorumları almak için <.localized_link href="/guides/server/accounts-and-projects">uzak projenizi</.localized_link> bir Git forge ile entegre edin: <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>, veya <.localized_link href="/guides/integrations/gitforge/entire">Tüm</.localized_link>.

Tuist projeniz Git platformunuzla bağlandıktan sonra, <.localized_link href="/cli/share">`tuist share`</.localized_link> CI'da başarılı bir uygulama derlemesinden sonra ekleyin. Tuist, pull/merge request'lerinize doğrudan bir önizleme bağlantısı gönderir; böylece inceleyenler yerel olarak derleme yapmadan test edebilir:

![Tuist Preview bağlantısı içeren GitHub uygulaması yorumu](/images/guides/features/github-app-with-preview.png)

## Otomasyonlar {#automations}

CI adımı eklemeden testçilere bildirim göndermek için **Ön izleme yayınlandı** eylemini <.localized_link href="/guides/features/automations#project-events">Automations</.localized_link> bölümünden seçin ve bir Slack veya webhook eylemi ekleyin.

Özel bir CI iş akışı için `tuist share` komutundan JSON çıktısı almak üzere `--json` kullanın:

```bash
tuist share --json
```

Sonucu, CI'dan Slack mesajı göndermek gibi özel otomasyonlar için kullanın. `url` anahtarı tam önizleme bağlantısını içerir; `qrCodeURL` ise önizlemeyi bir cihazda açmak için bir QR kod görüntüsünü işaret eder:

```json
{
  "id": 1234567890,
  "url": "https://tuist.dev/preview/1234567890",
  "qrCodeURL": "https://tuist.dev/preview/1234567890/qr-code.svg"
}
```
