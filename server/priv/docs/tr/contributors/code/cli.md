---
{
  "title": "CLI",
  "titleTemplate": ":title · Kod · Katkıcılar · Tuist",
  "description": "Tuist CLI'ye katkıda bulunun."
}
---
# CLI {#cli}

Kaynak: [github.com/tuist/tuist/tree/main/Tuist](https://github.com/tuist/tuist/tree/main/Tuist) ve [github.com/tuist/tuist/tree/main/cli](https://github.com/tuist/tuist/tree/main/cli)

## Ne işe yarar {#what-it-is-for}

CLI, Tuist'in kalbidir. Proje oluşturmayı, otomasyon iş akışlarını (test, run, graph ve inspect) yönetir ve kimlik doğrulama, önbellek, Insights, Previews, Registry ve seçici test gibi özellikler için Tuist sunucusuna arayüz sağlar.

## Nasıl katkıda bulunulur {#how-to-contribute}

### Gereksinimler {#requirements}

- macOS 14.0+
- Xcode 26+

### Yerel olarak kurulum {#set-up-locally}

- Depoyu klonlayın: `git clone git@github.com:tuist/tuist.git`
- Mise'ı şununla kurun: [resmi kurulum betiğini](https://mise.jdx.dev/getting-started.html) (Homebrew değil) ve şunu çalıştırın: `mise install`
- Tuist bağımlılıklarını kurun: `tuist install`
- Çalışma alanını oluşturun: `tuist generate`

Oluşturulan proje otomatik olarak açılır. Daha sonra yeniden açmanız gerekirse şunu çalıştırın: `open Tuist.xcworkspace`.

> [!NOTE]
> **`xed .`**
>
> Projeyi şunu kullanarak açmaya çalışırsanız `xed .`, Tuist tarafından oluşturulan çalışma alanı yerine paketi açar. Şunu kullanın: `Tuist.xcworkspace`.


### Tuist'i Çalıştır {#run-tuist}

#### Xcode'dan {#from-xcode}

Düzenleyin `tuist` şemasını ve şu gibi argümanları ayarlayın `generate --no-open`. Çalışma dizinini proje kök dizinine ayarlayın (veya şunu kullanın: `--path`).

> [!WARNING]
> **ProjectDescription derlemesi**
>
> CLI,  `ProjectDescription` derlenmesine bağımlıdır. Çalıştırılamazsa `Tuist-Workspace` şemasını öncelikle derleyin.


#### Terminalden {#from-the-terminal}

Önce çalışma alanını oluşturun:

```bash
tuist generate --no-open
```

Ardından `tuist` yürütülebilir dosyasını Xcode ile derleyin ve DerivedData'dan çalıştırın:

```bash
tuist_build_dir="$(xcodebuild -workspace Tuist.xcworkspace -scheme tuist -configuration Debug -destination 'platform=macOS' -showBuildSettings | awk -F' = ' '/BUILT_PRODUCTS_DIR/{print $2; exit}')"

"$tuist_build_dir/tuist" generate --path /path/to/project --no-open
```

Veya Swift Package Manager aracılığıyla:

```bash
swift build --product ProjectDescription
swift run tuist generate --path /path/to/project --no-open
```
