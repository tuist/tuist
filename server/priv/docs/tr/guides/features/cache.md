---
{
  "title": "Önbellek",
  "titleTemplate": ":title · Özellikler · Kılavuzlar · Tuist",
  "description": "Xcode, Gradle, Bazel, Elixir, Rust ve Struo için Tuist Önbellek ile derleme sürelerini optimize edin."
}
---
# Önbellek {#cache}

Derleme çıktıları ortamlar arasında paylaşılmadığı için aynı kodu defalarca yeniden derlemek zorunda kalırsınız. Tuist'in önbelleğe alma özelliği, çıktıları uzak sunucularda paylaşarak ekibinizin ve CI'ın halihazırda derlenmiş olanları yeniden derlemesine gerek kalmadan daha hızlı derlemeler yapmasını sağlar. Yerel ve uzak derleme önbelleklerinin derleme sistemleri arasında nasıl çalıştığı ve Xcode'un kendi önbelleklerinin ne olduğu hakkında bilgi için bkz. <.localized_link href="/references/concepts/build-cache">Derleme önbelleği nedir?</.localized_link>. Bir önbellek seçmeden önce derlemelerin neden yavaş olduğunu anlamak için bkz. [Yavaş derlemeler](https://tuist.dev/solutions/slow-builds).

Önbellek isabet oranı düştüğünde bildirim almak için bir <.localized_link href="/guides/features/automations#project-regressions">önbellek isabet oranı otomasyonu</.localized_link> ayarlayın..

Projenize veya dağıtım modelinize uygun önbellek iş akışını öğrenin:

<.home_cards>
  <.home_card
    title="Module cache"
    details="Cache individual modules as binaries for projects using Tuist's generated projects. Requires Tuist project generation."
    link="/guides/features/cache/module-cache"
/>
  <.home_card
    title="Xcode cache"
    details="Share Xcode compilation artifacts across environments. Works with any Xcode project, no project generation required."
    link="/guides/features/cache/xcode-cache"
/>
  <.home_card
    title="Gradle cache"
    details="Share Gradle build cache artifacts remotely. Includes build insights for performance visibility."
    link="/guides/features/cache/gradle-cache"
/>
  <.home_card
    title="Bazel cache"
    details="Point Bazel at Tuist's Remote Execution API cache to share action outputs across your team and CI."
    link="/guides/features/cache/bazel-cache"
/>
  <.home_card
    title="Elixir cache"
    details="Enable caching for supported Elixir dependencies and keep using Mix. Inspect cache hits and transfers in the dashboard."
    link="/guides/features/cache/elixir"
/>
  <.home_card
    title="Rust cache (experimental)"
    details="Reuse supported Rust compilation outputs and build-script runs locally and through Kura. Learn how to enable caching and inspect cache activity."
    supported_for="rust"
    link="/guides/features/cache/rust"
/>
  <.home_card
    title="Struo cache"
    details="Share cached script and graph action results across developer machines and CI with Struo's native Tuist provider."
    link="/guides/features/cache/struo"
/>
  <.home_card
    title="Self-hosting"
    details="Run cache nodes close to CI, offices, or regional compute and connect them to hosted or self-hosted Tuist."
    link="/guides/features/cache/self-hosting"
/>
</.home_cards>

> [!TIP]
> **Tuist Runners üzerinde en hızlı**
>
> Üzerinde <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>, önbellek runner'ın özel ağında barındırılır ve geliştirici makinelerinizin kullandığı önbellekle paylaşılır; böylece CI işleri, ayrı bir CI önbelleğini hazırlamaya gerek kalmadan doğrudan sıcak isabetler alır.


## Yüklemeleri CI ile sınırla {#restrict-uploads-to-ci}

Hesap yöneticileri, geliştiricileri salt okunur yaparken CI'ın önbellek çıktılarını yüklemesine izin verebilir. Hesabın **Önbellek** ayarlarını Tuist'te açın ve **Önbellek yükleme erişimi** olarak **Yalnızca CI ve hesap belirteçleri**. Bundan sonra, oturum açma ile kimliği doğrulanan üyeler hala önbellekten indirme yapabilir, ancak yüklemeler için CI OIDC kimlik doğrulaması veya şu gibi önbellek yazma kapsamlarına sahip bir hesap belirteci gerekir: `project:cache:write` veya `ci`.

Bunu, CI güvenilir önbellek üreticisi olduğunda ve yerel makinelerin yalnızca önbelleği tüketmesi gerektiğinde kullanın. Bu ayar yalnızca önbellek yükleme yetkilendirmesini etkiler.
