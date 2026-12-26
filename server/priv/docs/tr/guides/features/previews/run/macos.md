---
{
  "title": "macOS uygulamasıyla önizlemeleri çalıştır",
  "titleTemplate": ":title · Önizlemeler · Tuist",
  "description": "Uyumlu Apple önizlemelerini cihazlarda ve simülatörlerde çalıştırmak için Tuist macOS menü çubuğu uygulamasını kullanın."
}
---
# macOS uygulamasıyla önizlemeleri çalıştır

<div style="display: flex; flex-direction: column; align-items: center;">
    <img src="/logo.png" style="height: 100px;" />
    <a href="https://tuist.dev/download" style="text-decoration: none;">Download Tuist for macOS</a>
    <img src="/images/guides/features/menu-bar-app.png" style="width: 300px;" />
</div>

Apple önizlemeleri için Tuist macOS menü çubuğu uygulaması, derleme Xcode, Bazel veya Struo'dan gelmiş olsun, CLI'ye bir alternatiftir. Yayınlama iş akışının imzalama ve uygunluk gereksinimleri geçerliliğini korur.

## Kur {#install}

[Uygulamayı indir](https://tuist.dev/download) veya `brew install --cask tuist/tuist/tuist` ile kurun.

## Bir derlemeyi çalıştır {#run-a-build}

Menü çubuğu uygulamasında uyumlu bir cihaz veya simülatör seçin, ardından **Çalıştır** bir önizleme sayfasında.

macOS uygulaması öncelikle uygulama başına en son uyumlu önizlemeyi ister. Platform filtrelerini uygulamadan önce farklı uygulamaları seçen eski sunucularda, mevcut bir derlemeyi gizleyebilecek bir kesme sınırı dayatmadan sayfalanmış geçmişe geri döner.

Erişim ve düzenleme için bkz. <.localized_link href="/guides/features/previews#visibility">görünürlük ve izler</.localized_link>.
