---
{
  "title": "Rust projesi",
  "titleTemplate": ":title · Başlarken · Kılavuzlar · Tuist",
  "description": "Derlemeleri ve testleri, doctest'ler dahil olmak üzere izlemek ve kararsız testleri bulmak için Rust projenizi Tuist'e bağlayın."
}
---
# Rust projesi {#rust-project}

::: code-group

```text [Agent prompt]
Help me get started with Tuist. Follow the setup at:
https://tuist.dev/en/docs/guides/get-started/rust-project
```

:::

## Ön koşullar

- Cargo ile derlenmiş bir Rust projesi.
- Tuist CLI ve bir Tuist hesabı.

Tuist, mevcut Cargo projenizle çalışır. Bir Rust bağımlılığı eklemenize veya projenizin derlenme şeklini değiştirmenize gerek yoktur.

## Projeyi bağlama

<.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link> ve Rust'ı yükleyin. <.localized_link href="/guides/get-started#account-and-project">MCP hesap ve proje kurulumu</.localized_link> üzerinden `build_system: "cargo"` ile projeyi oluşturun veya yeniden kullanın; panodaki **Cargo (Rust)** seçeneği bir alternatiftir. Döndürülen proje tutamacını çalışma alanının kök `Cargo.toml` dosyasına ekleyin.:

```toml
[workspace.metadata.tuist]
project = "account/project"
# url = "https://your-tuist-server.example.com"
```

Cargo, `metadata` tablolarını yok sayar, bu nedenle projenizin derlenme şekli değişmez. `[workspace]` tablosu olmayan tek bir crate için bunun yerine `[package.metadata.tuist]` kullanın. Tablo, bir `tuist.toml` dosyasıyla aynı ayarları kabul eder; örneğin depoda başka derleme sistemleri için projeler de varsa bunun yerine bunu kullanabilirsiniz. Her ikisi de varsa, `tuist.toml` önceliklidir.

Tarayıcı girişi olmadan çalıştırmak için yetkilendirilmiş bir `TUIST_TOKEN` veya desteklenen bir iş yükü kimliği sağlayın. MCP kimlik doğrulaması, Cargo'nun Tuist sarmalayıcısını doğrulamaz. Sağlanan kimlik bilgileri olmadan etkileşimli kullanım için `tuist auth login` bir alternatiftir. Kişisel bir giriş yerine kapsamı belirlenmiş CI kimlik bilgilerini kullanın; bkz. <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteçleri</.localized_link>. Ayrıca bir yapılandırma dosyası eklemek yerine `TUIST_PROJECT` ve kendi barındırdığınız bir sunucu kullanıyorsanız `TUIST_URL` ayarlayabilirsiniz.

```sh
tuist cargo build --workspace
tuist cargo check --all-targets
tuist cargo test --workspace
```

Özellikler, araç zincirleri ve test filtreleri dahil olmak üzere normalde Cargo'ya ilettiğiniz aynı bağımsız değişkenleri kullanın. Tuist bir rapor yükleyemese bile Cargo olağan çıktısını ve çıkış kodunu korur.

## Cargo yazmaya devam edin

Şununla [mise'nin komut sarmalayıcıları](https://mise.jdx.dev/dev-tools/shims.html#command-wrappers) etkinleştirildiğinde, bunu `mise.toml` dosyasına ekleyin::

```toml
[wrappers.cargo]
command = "tuist"
args = ["cargo"]
```

Sarmalayıcıyı ekledikten sonra `mise reshim` komutunu çalıştırın. Ardından `cargo build` komutunu, `cargo check` ve `cargo test` komutlarını her zamanki gibi kullanabilirsiniz. Mise bunları sizin için Tuist üzerinden çalıştırır.

> [!TIP] Kodlama aracıları
> Bu, kodlama aracılarıyla çalışırken kullanışlıdır: `tuist` önekini eklemeleri hatırlatılmadan `cargo build` ve `cargo test` komutlarını çalıştırmaya devam edebilirler.

## Derleme önbelleği

`tuist cargo build`, uygun derlemeleri, bağımlılıkları ve derleme betiği çalıştırmalarını yerel olarak ve Kura'nın uzak önbelleği aracılığıyla otomatik olarak önbelleğe alır. Ek bir araç veya önbellek yapılandırmasına gerek yoktur. Önbellek deneyseldir, Apple silicon Mac'lerde nitelendirilmiştir ve henüz her derlemeyi kapsamaz. Desteklenen derlemeler, kimlik doğrulama ve yeniden kullanımı doğrulama hakkında bilgi için bkz. <.localized_link href="/guides/features/cache/rust">Rust önbelleği</.localized_link>.

## Derleme içgörüleri

Panoda **Derlemeler** sekmesini açarak derlemelerinizin ne kadar sürdüğünü görün ve yerel derlemeleri CI ile karşılaştırın. Derlemeyi seçerek derlenmesi en uzun süren crate'leri bulun ve uyarılar ile hataları inceleyin.

Derleyici zamanlamaları tek tek kaynak dosyalar için değil, crate'ler içindir. Bir derleme raporunu okuma hakkında daha fazla bilgi için bkz. <.localized_link href="/guides/features/build-insights/rust">Rust Derleme İçgörüleri</.localized_link>.

## Test içgörüleri

Testlerinizi her zamanki gibi çalıştırın:

```sh
tuist cargo test --workspace
```

Panoda **Testler** sekmesini açarak doctest'ler dahil olmak üzere geçen, başarısız olan ve yok sayılan testleri görün. Cargo paket sürelerini raporlar, ancak kararlı libtest test başına zamanlamaları göstermez.

Yalnızca doctest'leri çalıştırmak için:

```sh
tuist cargo test --doc
```

<.localized_link href="/guides/features/test-insights/rust">Rust Test İçgörüleri</.localized_link> ve <.localized_link href="/guides/features/test-insights/flaky-tests/rust">Rust Kararsız Testleri</.localized_link> sayfalarında daha fazlasını okuyun..

## Ticari Markalar {#trademarks}

Rust ve Cargo, Rust Foundation'ın ticari markalarıdır. Tuist, Rust Projesi veya Rust Foundation ile bağlantılı değildir veya bunlar tarafından onaylanmamıştır. Bu kılavuzlardaki Rust logosu © Rust Foundation'a aittir ve şu lisans altında kullanılmaktadır: [CC BY 4.0](https://creativecommons.org/licenses/by/4.0/) ve sayfa temasına uyum sağlayan tek bir renkte gösterilir.
