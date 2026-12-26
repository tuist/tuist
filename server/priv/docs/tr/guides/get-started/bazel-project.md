---
{
  "title": "Bazel projesi",
  "titleTemplate": ":title · Başlangıç · Kılavuzlar · Tuist",
  "description": "Herhangi bir BUILD dosyasını değiştirmeden, Bazel çalışma alanını paylaşılan bir uzak önbellek ve CI genelinde derleme ve test içgörüleri için Tuist'e bağlayın."
}
---
# Bazel projesi {#bazel-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/bazel-project
```

:::

Mevcut bir Bazel çalışma alanını Tuist'e bağlamak için bu yolu izleyin. Tuist, bir [Remote Execution API](https://github.com/bazelbuild/remote-apis) önbelleğini uzak önbellek olarak Bazel'e bağlar ve her derlemeyi ve testi panoda görünür verilere dönüştüren bir Build Event Service akışı sunar. Tuist'in Bazel'e neler kattığına genel bir bakış için [Tuist ile Bazel](https://tuist.dev/build-systems/bazel). Başka bir Bazel sağlayıcısından geçiş yapıyorsanız, [BuildBuddy](https://tuist.dev/compare/buildbuddy) ve [EngFlow](https://tuist.dev/compare/engflow) karşılaştırmaları nelerin değiştiğini kapsar.

Aşağıdaki her bölüm, günümüzde eksik olan şeylerle başlar ve ardından bu açığı dolduran özelliği adım adım anlatır.

## Ön koşullar

- Bir Bazel çalışma alanı (kök dizinde bir `WORKSPACE` veya `MODULE.bazel`) ve `PATH`'inizde Bazel.
- <.localized_link href="/guides/install-tuist">Tuist komut satırı arayüzü</.localized_link>.

## Çalışma alanını bağlama

Ajan destekli bir kurulum için `build_system: "bazel"` ile <.localized_link href="/guides/get-started#account-and-project">MCP hesap ve proje oluşturma</.localized_link> adımlarını izleyin, ardından `get_bazel_integration_guide` komutunu çağırın. Bu, `tuist.toml` içindeki mevcut projeyi bağlar, `tuist bazel setup` aracılığıyla Bazel'i yapılandırır ve MCP üzerinden önbellek ve derleme kanıtlarını doğrular. Yetkilendirilmiş bir `TUIST_TOKEN` veya desteklenen iş yükü kimliği tarayıcı oturum açmayı önler; kurulum ve kimlik bilgisi yardımcısı için yine de Tuist CLI gereklidir.

Bunun yerine etkileşimli kurulum için:

Bazel çalışma alanının kök dizininden `tuist init` komutunu çalıştırın. Tuist, `WORKSPACE` / `MODULE.bazel` dosyalarını algılar ve **Bazel çalışma alanını entegre et**. Tarayıcıda kimlik doğrulaması yapın ve projeye sahip olması gereken hesabı seçin.

```bash
tuist init
```

MCP yerine CLI kurulumunu seçtiğinizde, önce CLI için kimlik doğrulaması yapın, ardından etkileşimsiz formu kullanın:

```bash
tuist init --build-system bazel --name <project-handle> --account <account>
```

init tamamlandığında, Tuist:

1. Çalışma alanının kök dizinine proje tanıtıcısıyla birlikte bir `tuist.toml` yazar.
2. `.bazelrc` dosyanızın yanına, en yakın Tuist önbellek bölgesine bağlanan ve çalışma alanı başına kimlik bilgisi yardımcısı ile doğrulanan bir `.bazelrc.tuist` yazar.
3. `.bazelrc` dosyanıza bir `try-import %workspace%/.bazelrc.tuist` satırı ekler.

`try-import` satırını commit edin. Her makinede aynıdır. `.bazelrc.tuist` dosyasını `.gitignore` dosyanıza ekleyin. Kimlik bilgisi yardımcısı yolu kullanıcı başına ve önbellek bölgesi konum başına olduğundan paylaşılmamalıdır.

Çalışma alanı bağlandıktan sonra aşağıdaki özelliklerin tümü otomatik olarak etkinleşir.

## Uzak önbellek

Bazel'in kendi yerel disk önbelleği `~/.cache/bazel` altında (veya `--disk_cache`'ın işaret ettiği herhangi bir yerde) bulunur. Bir geliştiricinin makinesindeki bir önbellek isabeti başka kimseye ulaşmaz ve CI iş konteynerleri her çalıştırmada boş bir önbellekle başlar.

Bazel'in [Remote Execution API](https://github.com/bazelbuild/remote-apis) aynı önbelleği paylaşılan bir uç noktaya genişletmek için kullanılan protokoldür. Tuist bu protokolü destekler. `.bazelrc.tuist` yerine oturduktan sonra, Bazel çıktıları zaten paylaşılan önbellekte bulunan eylemleri atlar ve bunun yerine bunları indirir. Bir makinedeki iş, aynı revizyonu derleyen diğer tüm makinelere fayda sağlar.

Aynı revizyona karşı iki temiz derleme ile doğrulayın (yerel olarak veya biri yerel + biri CI):

```bash
bazel clean
bazel build //...
```

İkinci çalıştırmanın özeti önbellek isabetlerini göstermelidir. **Önbellek** panoda zaman içindeki isabet oranlarını görmek için.

## Derleme ve test içgörüleri

Bazel'in derleme olay akışı ve test bazlı XML raporları her çalıştırmada üretilir. Bir hafta boyunca hedef düzeyindeki süreleri karşılaştırmak veya birkaç CI çalıştırması boyunca kararsız hale gelen bir testi tespit etmek, bu olayları bir yerde toplamayı ve birleştirmeyi gerektirir.

Bazel'in halihazırda yaydığı Build Event Service protokolü tam olarak bunun için tasarlanmıştır. `tuist init` komutunun oluşturduğu `.bazelrc.tuist`, BES akışını Tuist'e bağlayacak şekilde yapılandırır; böylece bir sonraki `bazel build` ve `bazel test` çalıştırmalarında derleme ve test içgörüleri akmaya başlar. Ekstra yapılandırma gerekmez. Açın **Derlemeler** ve **Testler** panoda verileri görmek için.

## Ekibi dahil edin

Önbellek isabetleri ve içgörüler, projeye bağlı kişi sayısıyla birlikte katlanarak artar. Pano üzerindeki hesap ayarlarından ekip arkadaşlarınızı kuruluşa davet edin ve katılım sürecinin kişi başı bir `tuist auth login` komutu yerine sadece bir tıklamayla tamamlanması için <.localized_link href="/guides/integrations/authentication/sso">Tek Oturum Açma</.localized_link> (Google, Okta, Microsoft) ayarlarını yapın..
