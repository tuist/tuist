---
{
  "title": "Xcode Build Insights",
  "titleTemplate": ":title · Build Insights · ფუნქციები · გიდები · Tuist",
  "description": "თვალყური ადევნეთ Xcode-ის ბილდის ანალიტიკას Tuist-ის დეშბორდში ლოკალური და CI ბილდების წარმადობის მონიტორინგისთვის."
}
---
# Xcode-ის ბილდის ინსაითები {#xcode-build-insights}

დიდ პროექტებზე მუშაობა არ უნდა მოითხოვდეს ერთი და იმავე კოდის ხელახლა კომპილირებას. Tuist Build Insights საშუალებას გაძლევთ თვალყური ადევნოთ ბილდის ანალიტიკას, რათა გამოავლინოთ ტენდენციები მანამ, სანამ ლოკალური და CI ბილდების დრო შეფერხების მიზეზი გახდება.

ბილდის ინსაითები იმართება `tuist inspect build` ბრძანებით, რომელიც ჩვეულებრივ ემატება თქვენი სქემის post-action-ს.

ლოკალური ბილდის დროის თვალთვალის დასაწყებად, შეგიძლიათ გამოიყენოთ `tuist inspect build` ბრძანება, რომელიც უნდა დაამატოთ თქვენი სქემის post-action-ში:

![Post-action ბილდების შესამოწმებლად](/images/guides/features/build-insights/inspect-build-scheme-post-action.png)

> [!NOTE]
> ბილდის კონფიგურაციის დასაფიქსირებლად, ველში "Provide build settings from" მიუთითეთ ეგზექეთლი ან თქვენი მთავარი ბილდის target-ი.

> [!NOTE]
> post-scheme action არ სრულდება, თუ ბილდი წარუმატებლად დასრულდა.
>
> ამ შემთხვევაში მისი შესრულება შეგიძლიათ `runPostActionsOnFailure` -ზე `YES` ელემენტზე `<BuildAction>` სქემის `.xcscheme` ფაილში:
>
> ```diff
> <BuildAction
>    buildImplicitDependencies="YES"
>    parallelizeBuildables="YES"
> +  runPostActionsOnFailure="YES">
> ```

თვის [Mise](https://mise.jdx.dev/)-ისთვის, გაააქტიურეთ `tuist` post-action გარემოში:

```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect build
```

> [!TIP]
> **Mise-ის ბილიკების რეზოლუცია**
>
> თქვენი გარემოს `PATH` არ გადაეცემა სქემის post action-ს, ამიტომ გამოიყენეთ Mise-ის აბსოლუტური ბილიკი. ეს დამოკიდებულია იმაზე, თუ როგორ დააყენეთ Mise. ბილდის პარამეტრები უნდა გადაეცეს target-ს, რათა `mise` შეძლოს გაშვება `$SRCROOT`.

თვის [Homebrew](https://brew.sh/)-ისთვის, დაამატეთ Homebrew-ის ბილიკები post-action გარემოში:

```sh
export PATH="/opt/homebrew/bin:/usr/local/bin:$PATH"
tuist inspect build
```

ავტორიზაციის შემდეგ, ლოკალური ბილდები აღირიცხება და ხელმისაწვდომი ხდება Tuist-ის დეშბორდიდან:

> [!TIP]
> დეშბორდთან სწრაფად წვდომისთვის, გაუშვით `tuist project show --web` CLI-დან.

![დეშბორდი ბილდის ინსაითებით](/images/guides/features/build-insights/builds-dashboard.png)

<!-- @snippet: ./_xcode-ci -->

<!-- @snippet: ./_xcode-network-trusted -->

<!-- @snippet: ./_xcode-machine-metrics -->

<!-- @snippet: ./_xcode-actor-claim -->

<!-- @snippet: ./_xcode-custom-metadata -->
