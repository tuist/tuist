---
{
  "title": "Oluşturulan Xcode projesi",
  "titleTemplate": ":title · Derleme içgörüleri · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist dashboard'ında Tuist tarafından oluşturulan bir Xcode projesi için derleme içgörülerini takip edin."
}
---
# Oluşturulan Xcode projesi {#generated-xcode-project-build-insights}

> [!NOTE]
> Otomatik oluşturulan şemalar otomatik olarak `tuist inspect build` post-action'ı içerir.
>
> Oluşturulan şemalarda derleme içgörülerini takip etmek istemiyorsanız, şunu kullanarak devre dışı bırakın: [buildInsightsDisabled](https://projectdescription.tuist.dev/documentation/projectdescription/tuist).

Özel şemalara sahip oluşturulan projeler kullanıyorsanız, post-action'ı kendiniz eklemeniz gerekir. Şunun için:  [Mise](https://mise.jdx.dev/):

```swift
let project = Project(
    name: "MyProject",
    targets: [
        // Your targets
    ],
    schemes: [
        .scheme(
            name: "MyApp",
            shared: true,
            buildAction: .buildAction(
                targets: ["MyApp"],
                postActions: [
                    .executionAction(
                        title: "Inspect Build",
                        scriptText: """
                        $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
                        """,
                        target: "MyApp"
                    )
                ],
                runPostActionsOnFailure: true
            ),
            runAction: .runAction(configuration: "Debug")
        )
    ]
)
```

Mise kullanmıyorsanız, şunun `tuist` kullanılabilir olduğundan emin olun, çünkü Xcode post-action'ları shell'inizin `PATH`. Şunun için:  [Homebrew](https://brew.sh/) kurulumları için:

```swift
buildAction: .buildAction(
    targets: ["MyApp"],
    postActions: [
        .executionAction(
            title: "Inspect Build",
            scriptText: """
            export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
            tuist inspect build
            """,
            target: "MyApp"
        )
    ],
    runPostActionsOnFailure: true
)
```

<!-- @snippet: ./_xcode-ci -->

<!-- @snippet: ./_xcode-network-trusted -->

<!-- @snippet: ./_xcode-machine-metrics -->

<!-- @snippet: ./_xcode-actor-claim -->

<!-- @snippet: ./_xcode-custom-metadata -->
