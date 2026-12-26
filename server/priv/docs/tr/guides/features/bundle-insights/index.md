---
{
  "title": "Paket içgörüleri",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "iOS ve Android paket boyutlarını takip edin, yayınlamadan önce gerilemeleri tespit edin ve Tuist Bundle Insights ile uygulamanızı hafif tutun."
}
---
# Paket içgörüleri {#bundle-insights}

Uygulamanıza daha fazla özellik ekledikçe paketiniz büyümeye devam eder. Bu büyümenin bir kısmı kaçınılmazdır, ancak büyük bir kısmı öyle değildir: yinelenen varlıklar, kullanılmayan semboller ve platforma özgü atıklar hepsi birikir. Tuist Bundle Insights hem **Apple** ve **Android** paketlerini destekler; uygulamanızın boyutunun küçük kalmasına yardımcı olacak araçlar ve içgörüler sunar ve zaman içindeki eğilimi takip eder.

Sürüm dalınızda yükleme veya indirme boyutu arttığında ekibinizi bilgilendirmek için <.localized_link href="/guides/features/automations#project-regressions">Otomasyonlar</.localized_link> kullanın.

<.home_cards>
  <.home_card
    title="Apple"
    details="Analyze .ipa, .xcarchive, and .app bundles for iOS, macOS, watchOS, and tvOS apps."
    link="/guides/features/bundle-insights/apple"
    supported_for="apple"
/>
  <.home_card
    title="Android"
    details="Analyze .aab and .apk bundles for Android apps."
    link="/guides/features/bundle-insights/android"
    supported_for="android"
/>
</.home_cards>
