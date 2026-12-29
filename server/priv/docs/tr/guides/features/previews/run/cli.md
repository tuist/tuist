---
{
  "title": "CLI ile önizlemeleri çalıştır",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Tuist CLI ile mobil uygulamaları, macOS uygulamalarını ve komut satırı önizlemelerini çalıştırın."
}
---
# CLI ile önizlemeleri çalıştır

Yükle <.localized_link href="/guides/install-tuist">Tuist CLI</.localized_link>, ardından paylaşılan bir önizleme bağlantısını çalıştırın. Önizlemeyi oluşturan derleme sistemine ihtiyacınız yoktur:

```bash
tuist run {url}
```

Tuist, işletim sisteminiz, CPU mimariniz ve hedefiniz için uyumlu bir derleme seçer. Özel önizlemeler kimlik doğrulama ve proje erişimi gerektirir.

## Mobil uygulamalar {#mobile-applications}

Bağlı bir cihaz veya simülatör seçin:

```bash
tuist run --device "My device" {url}
```

Android cihazlar ve emülatörler ADB üzerinden bağlanmalıdır. APK'yı önizleme sayfasından indirip, bu kaynaktan kuruluma izin veren bir Android cihaza da yükleyebilirsiniz. Apple derlemeleri hedef platformla eşleşmeli ve imzalama gereksinimlerini karşılamalıdır. Bir IPA için, yüklemek üzere hedef cihazda önizleme bağlantısını açın.

## Komut satırı önizlemeleri {#command-line-previews}

Argümanları `--` işaretinden sonra iletin:

```bash
tuist run {url} -- --help
tuist run {url} -- build --configuration Release
```

`--` işaretinden sonraki her şey, `--verbose` dahil olmak üzere olduğu gibi iletilir, `--quiet` ve `--path`. Alt argümanlar Tuist komut analitiğinden hariç tutulur.

Önizleme, çalışma dizininiz, ortamınız ve terminal giriş/çıkışınızla çalışır ve yürütülebilir dosyanın çıkış durumunu döndürür. Kurulu bir CLI'ın yerine geçmez veya onu `PATH`'e eklemez. CLI dağıtımları, oluşturulan projelerin onlara başvurmaya devam edebilmesi için çalıştırma sonrası Tuist'in yerel `previews` önbelleğinde kalır; bu önbelleğin silinmesi, bu başvuruların hedeflerini de kaldırır.

Masaüstü ve CLI önizlemeleri bir sandbox'ta değil, geçerli kullanıcı olarak çalışır. Yalnızca güvendiğiniz yazarlardan ve PR'lerden gelen derlemeleri çalıştırın.

## Bir sürüm seçin {#select-a-version}

`tuist run` ayrıca `latest` ile bir uygulama adını, bir dal adını veya bir commit hash'ini kabul eder:

```bash
tuist run App@latest # Latest App preview associated with the project's default branch
tuist run App@my-feature-branch # Latest App preview associated with a branch
tuist run App@00dde7f56b1b8795a26b8085a781fb3715e834be # Preview associated with a commit
```

Bu seçiciler, ilgili Git meta verilerinin yayınlanmış olmasını gerektirir. Git meta verilerini atlayan iş akışları için bunun yerine belirli önizleme URL'sini kullanın.

Erişim ve organizasyon için bakınız: <.localized_link href="/guides/features/previews#visibility">görünürlük ve track'ler</.localized_link>.
