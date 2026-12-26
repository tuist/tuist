---
{
  "title": "Tuist'i Kur",
  "titleTemplate": ":title · Kılavuzlar · Tuist",
  "description": "Tuist komut satırı arayüzünü macOS veya Linux üzerinde mise veya Homebrew ile kurun ve ekipler ile sürekli entegrasyon için bir sürüm sabitleyin."
}
---
# Tuist'i Kur {#install-tuist}

Tuist komut satırı arayüzü **macOS** ve **Linux** üzerinde çalışır ve Xcode, oluşturulmuş, Gradle, Bazel ve Rust projelerinizi Tuist'in önbellek, içgörüler ve çalıştırıcı altyapısına bağlar. Tuist'i [kaynak koddan](https://github.com/tuist/tuist)derleyebilseniz de, geçerli ve doğrulanabilir bir kurulum sağlamak için aşağıdaki kurulum yöntemlerinden birini kullanmanızı öneririz. Elixir projeleri bunun yerine `tuist_ex` Hex paketini kullanır ve CLI'a ihtiyaç duymaz.

## Mise {#recommended-mise}

> [!NOTE]
> Mise kurulu değilse, [başlangıç kılavuzunu](https://mise.jdx.dev/getting-started.html) izleyin. Farklı ortamlarda araçların deterministik sürümlerini garanti etmesi gereken ekipler veya kuruluşlar [Homebrew](https://brew.sh) için önerilen bir alternatiftir.


Homebrew gibi bir aracı global olarak kurup etkinleştiren araçların aksine, **Mise bir sürümü** global olarak veya bir projeye özel sabitler. Tuist'i kurmak ve etkinleştirmek için `mise use` komutunu çalıştırın:

```bash
mise use tuist@x.y.z          # Install and pin tuist-x.y.z in the current project
mise use tuist@latest          # Install and pin the latest tuist in the current project
mise use -g tuist@x.y.z       # Install and pin tuist-x.y.z as the global default
mise use -g tuist@system       # Use the system's tuist as the global default
```

Zaten `mise.toml` dosyasında bir Tuist sürümü sabitlenmiş bir projeyi klonlarsanız, onu kurmak için `mise install` komutunu çalıştırın.

> [!TIP]
> `tuist@latest`, en son **kararlı** sürüme çözümlenir. Tuist ayrıca ön sürüm canary ve sürüm adayı derlemeleri de yayınlar; bunlar yalnızca isteğe bağlıdır ve `latest` tarafından asla çözümlenmez. Güvenebileceğiniz kararlı bir sürüm satırını nasıl sabitleyeceğinizi ve ön sürümlere nasıl dahil olabileceğinizi öğrenmek için <.localized_link href="/cli/release/channels">Sürüm kanalları</.localized_link>'na bakın.

<details>
<summary>Linux support</summary>

Linux üzerinde Tuist yalnızca Mise aracılığıyla kullanılabilir. Xcode'a bağlı olan komutlar (`tuist generate` gibi) Linux'ta kullanılamaz, ancak `tuist inspect bundle` gibi platformdan bağımsız komutlar beklendiği gibi çalışır.

</details>


## Homebrew (yalnızca macOS) {#recommended-homebrew}

Tuist'i [Homebrew](https://brew.sh) ve [formüllerimizi](https://github.com/tuist/homebrew-tuist):

```bash
brew tap tuist/tuist
brew install --formula tuist
brew install --formula tuist@x.y.z
```

> [!TIP]
> **İkili dosyaların özgünlüğünü doğrulama**
>
> Sertifikanın ekibinin `U6LC622NKF` olup olmadığını kontrol eden aşağıdaki komutu çalıştırarak kurulumunuzdaki ikili dosyaların bizim tarafımızdan derlendiğini doğrulayabilirsiniz.:
>
> ```bash
> curl -fsSL "https://tuist.dev/verify.sh" | bash
> ```

## HTTP proxy {#http-proxy}

Ağınız giden trafiği bir HTTP proxy üzerinden yönlendiriyorsa, <.localized_link href="/guides/integrations/http-proxy">HTTP proxy kılavuzu</.localized_link>'na bakın..

## Sonraki adımlar {#next-steps}

- Projenizi Tuist'e bağlamak için <.localized_link href="/guides/get-started">Başlangıç kılavuzu</.localized_link>'nu izleyin.
- Keşfedin [mühendislik ekipleri ve kodlama ajanları için Tuist'in derleme altyapısını](https://tuist.dev) daha geniş ürün bağlamı için.
