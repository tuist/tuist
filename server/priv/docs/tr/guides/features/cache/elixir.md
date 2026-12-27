---
title: Elixir önbelleği
titleTemplate: ":title · Önbellek · Kılavuzlar · Tuist"
description: Elixir projeniz için bağımlılık önbelleğe almayı etkinleştirin ve Mix kullanmaya devam edin.
---

# Elixir önbelleği

Tuist, derlenmiş bağımlılıkları yerel olarak ve CI derlemeleri arasında yeniden kullanır. Bir kez etkinleştirin,
sonra kullanmaya devam edin `mix compile` ve `mix test`.

## Kurulum

Takip edin <.localized_link href="/guides/get-started/elixir-project#set-up-tuist">Elixir ile başlayın</.localized_link> . Paylaşılan kurulum, derleme ve test içgörülerinin yanı sıra bağımlılık önbelleğe almayı etkinleştirir; ekstra önbellek kurulumuna gerek yoktur.

`cache: true` desteklenen Hex ve Git bağımlılıklarını otomatik olarak seçer;
bunları listelemenize gerek yoktur. Yerel/özel derleme ve yerel bağımlılıklar
Mix üzerinden normal şekilde devam eder. Uygulamanızın kaynak dosyaları önbelleğe alınmaz.

## Her zamanki gibi derleyin

```sh
mix compile
mix test
```

Bir bağımlılığın derlenmesi gerektiğinde, Tuist önce yerel önbelleği, ardından paylaşılan
uzak önbelleği kontrol eder. Bir ıskalama normal şekilde derlenir ve sonuç gelecekteki derlemeler için saklanır.
Mix tarafından güncel kabul edilen seçilmiş, desteklenen bağımlılıklar, derlenmiş çıktıları mevcut ve geçerli olduğunda yerel
isabet olarak sayılır; önbellek aramasına
gerek yoktur. Kimlik doğrulama veya önbellek kullanılamıyorsa, Mix yine de normal şekilde derlenir.

## Önbellek isabetlerinizi görün

Açın **Mix Önbelleği** projenizin panelinde isabet oranları, aktarımlar ve son
derlemeleri görmek için. Bir derlemenin **Mix önbelleği** sekmesini seçerek hangi görevlerin isabet ettiğini veya ıskaladığını görün.
**CAS Çıktıları** gerçek uzak indirmeleri ve yüklemeleri gösterir; yerel isabetler
uzak aktarım kayıtları oluşturmaz. Halihazırda güncel olan çıktıların yeniden kullanımı isabet oranına katkıda bulunur
ancak aktarım baytı, geri yükleme gecikmesi veya tahmini tasarruf süresi olmaz.

Bir geri yüklemeyi denemek için, desteklenen bir bağımlılığın derlenmiş çıktısını temizleyin ve tekrar derleyin:

```sh
mix deps.clean nimble_options --build
mix compile
```

Değiştirin `nimble_options` projenizin kullandığı ve önbelleği zaten
doldurmuş bir bağımlılık ile. Aynı Mix ortamını ve derleyici ayarlarını koruyun.

## Yalnızca gerektiğinde özelleştirin

Çoğu proje aynı şekilde devam edebilir `cache: true`. İstisnalar için bir anahtar kelime listesi kullanın:

```elixir
tuist: [
  project: "your-account/your-project",
  cache: [exclude: [:a_dependency_with_compile_time_side_effects]]
]
```

- **Ekstra derleme zamanı girdileri:** harici dosyaları şununla bildirin: `inputs: ["schemas"]`
  ve ortam değişkenlerini şununla bildirin: `env: ["COMPILER_OPTION"]`.
- **Yalnızca yerel:** ayarla `remote: false`.
- **Uzak sunucuya yükleme yok:** ayarla `upload: false`. Sunucu izinleri erişimi kontrol etmeye devam eder.
- **Önbelleğe almayı devre dışı bırak:** ayarla `cache: false`.

> [!ÖNEMLİ]
> Derleme, keyfi Elixir kodu çalıştırabilir. Ek girdiler bildirin ve
> zaman/ağ bağımlı kodu veya yan etkileri çalıştırılması gereken bağımlılıkları hariç tutun
> her derlemede. Önbelleğe alınan derleme çıktıları gizli bilgileri içerebilir ve önbelleğe yazan işlemler
> güvenilen kod üreticileridir: güvenilmeyen işlere önbelleğe yazma kimlik bilgileri vermeyin.

Bağımlılık seçimi, farklı checkout yolları arasında yeniden kullanım, sorun giderme
ve uygulama ayrıntıları için bkz.
<.localized_link href="/guides/features/cache/elixir-advanced">gelişmiş Elixir önbellek yapılandırması</.localized_link>.
