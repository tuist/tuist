---
{
  "title": "გენერირებული Xcode-ის პროექტი",
  "titleTemplate": ":title · ბილდის ინსაითები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "Tuist-ის გენერირებული Xcode-ის პროექტის ბილდის ანალიტიკის თვალთვალი Tuist-ის დეშბორდზე."
}
---
# გენერირებული Xcode-ის პროექტი {#generated-xcode-project-build-insights}

> [!NOTE]
> ავტომატურად გენერირებული სქემები ავტომატურად შეიცავენ `tuist inspect build` post-action-ს.
>
> თუ გენერირებულ სქემებში ბილდის ინსაითების თვალთვალი არ გსურთ, გამორთეთ ის გამოყენებით [buildInsightsDisabled](https://projectdescription.tuist.dev/documentation/projectdescription/tuist).

თუ იყენებთ გენერირებულ პროექტებს მორგებული სქემებით, post-action-ის დამატება თავად მოგიწევთ. რაც შეეხება [Mise](https://mise.jdx.dev/):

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

თუ არ იყენებთ Mise-ს, დარწმუნდით, რომ `tuist` ის ხელმისაწვდომია სქემის გარემოში, რადგან Xcode-ის post-action-ები არ იღებს თქვენი shell-ის `PATH`. რაც შეეხება [Homebrew](https://brew.sh/) ინსტალაციებისთვის:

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
