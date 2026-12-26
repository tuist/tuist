---
{
  "title": "Xcode Derleme İçgörüleri",
  "titleTemplate": ":title · Derleme İçgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Yerel ve CI derleme performansını izlemek için Tuist kontrol panelinde Xcode derleme analizlerini takip edin."
}
---
# Xcode derleme içgörüleri {#xcode-build-insights}

Büyük projeler üzerinde çalışmak, aynı kodu defalarca yeniden derlemeyi gerektirmemelidir. Tuist Derleme İçgörüleri, yerel ve CI derleme süreleri dar boğaza dönüşmeden önce eğilimleri belirleyebilmeniz için derleme analizlerini takip etmenize olanak tanır.

Derleme içgörüleri,  `tuist inspect build` komutu tarafından oluşturulur ve genellikle şemanızın post-action adımına eklenir.

Yerel derleme sürelerini takip etmeye başlamak için  `tuist inspect build` komutunu şemanızın post-action adımına ekleyebilirsiniz:

![Derlemeleri incelemek için post-action](/images/guides/features/build-insights/inspect-build-scheme-post-action.png)

> [!NOTE]
> Derleme yapılandırmasını yakalamak için "Provide build settings from" alanını yürütülebilir dosyaya veya ana derleme hedefinize ayarlayın.

> [!NOTE]
> Derleme başarısız olduğunda post-scheme eylemi yürütülmez.
>
> Bu durumda,  `runPostActionsOnFailure` olarak ayarlayarak  `YES` şemanın  `<BuildAction>` öğesinin  `.xcscheme` dosyasında:
>
> ```diff
> <BuildAction
>    buildImplicitDependencies="YES"
>    parallelizeBuildables="YES"
> +  runPostActionsOnFailure="YES">
> ```

Şunun için: [Mise](https://mise.jdx.dev/), şunu etkinleştirin: `tuist` post-action ortamında:

```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
```

> [!TIP]
> **Mise yol çözümlemesi**
>
> Ortamınızın  `PATH` şema post action tarafından devralınmaz, bu nedenle Mise'ın mutlak yolunu kullanın. Bu, Mise'ı nasıl kurduğunuza bağlıdır. Derleme ayarları bir hedeften devralınmalıdır, böylece  `mise` şuradan çalışabilir: `$SRCROOT`.

Şunun için: [Homebrew](https://brew.sh/), Homebrew yollarını post-action ortamına ekleyin:

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
tuist inspect build
```

Giriş yaptıktan sonra, yerel derlemeler takip edilir ve Tuist kontrol panelinden kullanılabilir hale gelir:

> [!TIP]
> Kontrol paneline hızlıca erişmek için  `tuist project show --web` komutunu CLI'dan çalıştırın.

![Derleme içgörüleri içeren kontrol paneli](/images/guides/features/build-insights/builds-dashboard.png)

<!-- @snippet: ./_xcode-ci -->

<!-- @snippet: ./_xcode-network-trusted -->

<!-- @snippet: ./_xcode-machine-metrics -->

<!-- @snippet: ./_xcode-actor-claim -->

<!-- @snippet: ./_xcode-custom-metadata -->
