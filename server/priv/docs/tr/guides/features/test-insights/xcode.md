---
{
  "title": "Xcode Test Insights",
  "titleTemplate": ":title · Test Insights · Özellikler · Kılavuzlar · Tuist",
  "description": "Tuist Test Insights ile yavaş ve kararsız testleri belirlemek için Xcode test analizlerini takip edin."
}
---
# Xcode test insights {#xcode-test-insights}

Tuist Test Insights, yavaş testleri belirleyerek veya başarısız CI çalıştırmalarını hızlıca anlayarak test paketinizin sağlığını izlemeniz için size Xcode test analizleri sunar. Test paketiniz büyüdükçe, giderek yavaşlayan testler veya aralıklı hatalar gibi eğilimleri fark etmek giderek zorlaşır. Tuist Test Insights, hızlı ve güvenilir bir test paketini sürdürmek için ihtiyacınız olan görünürlüğü sağlar.

Test Insights ile şu gibi sorulara yanıt bulabilirsiniz:
- Testlerim yavaşladı mı? Hangileri?
- Hangi testler kararsız ve ilgi bekliyor?
- CI çalıştırmam neden başarısız oldu?

## Kurulum {#setup}

Testlerinizi takip etmeye başlamak için, şemanızın test post-action'ına `tuist inspect test` komutunu ekleyerek bu komutu kullanabilirsiniz:

![Testleri incelemek için post-action](/images/guides/features/build-insights/inspect-test-scheme-post-action.png)

Eğer [Mise](https://mise.jdx.dev/) kullanıyorsanız, betiğinizin post-action ortamında `tuist`'ı etkinleştirmesi gerekecektir:
```sh
# -C ensures that Mise loads the configuration from the Mise configuration
# file in the project's root directory.
$HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
```

> [!TIP]
> **Mise ve proje yolları**
>
> Ortamınızın `PATH` ortam değişkeni scheme post action tarafından devralınmaz, bu nedenle Mise'ın mutlak yolunu kullanmanız gerekir,
> bu da Mise'ı nasıl kurduğunuza bağlı olacaktır. Ayrıca, projenizdeki bir target'tan derleme ayarlarını devralmayı unutmayın, böylece
> Mise'ı $SRCROOT tarafından işaret edilen dizinden çalıştırabilirsiniz.

Tuist hesabınıza giriş yaptığınız sürece test çalıştırmalarınız artık takip edilmektedir. Test insights'larınıza Tuist kontrol panelinden erişebilir ve zaman içinde nasıl geliştiğini görebilirsiniz:

![Test insights'ları içeren kontrol paneli](/images/guides/features/build-insights/tests-dashboard.png)

Genel eğilimlerin yanı sıra, CI üzerindeki hataları veya yavaş testleri ayıklarken olduğu gibi, her bir testin derinliklerine de inebilirsiniz:

![Test detayı](/images/guides/features/build-insights/test-detail.png)

## Oluşturulan projeler {#generated-projects}

> [!NOTE]
> Otomatik olarak oluşturulan şemalar, `tuist inspect test` post-action'ını otomatik olarak içerir.
>
> Otomatik olarak oluşturulan şemalarınızda test insights'larını takip etmekle ilgilenmiyorsanız, bunları [testInsightsDisabled](https://projectdescription.tuist.dev/documentation/projectdescription/tuist) oluşturma seçeneğini kullanarak devre dışı bırakın.

Özel şemalara sahip oluşturulmuş projeler kullanıyorsanız, test insights'ları için post-action'lar ayarlayabilirsiniz:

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
            buildAction: .buildAction(targets: ["MyApp"]),
            testAction: .testAction(
                targets: ["MyAppTests"],
                postActions: [
                    // Test insights: Track test duration and flakiness
                    .executionAction(
                        title: "Inspect Test",
                        scriptText: """
                        $HOME/.local/bin/mise x -C $SRCROOT -- tuist inspect test
                        """,
                        target: "MyAppTests"
                    )
                ]
            ),
            runAction: .runAction(configuration: "Debug")
        )
    ]
)
```

Mise kullanmıyorsanız, betikleriniz şu şekilde basitleştirilebilir:

```swift
testAction: .testAction(
    targets: ["MyAppTests"],
    postActions: [
        .executionAction(
            title: "Inspect Test",
            scriptText: "tuist inspect test"
        )
    ]
)
```

## Sürekli entegrasyon {#continuous-integration}

CI üzerinde test insights'larını takip etmek için, CI'ınızın <.localized_link href="/guides/server/authentication#continuous-integration">kimliğinin doğrulandığından</.localized_link> emin olmanız gerekir..

Ayrıca, şunlardan birini yapmanız gerekir:
- `xcodebuild` eylemlerini çağırırken <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> komutunu kullanın.
- `xcodebuild` çağrınıza `-resultBundlePath` ekleyin.

`xcodebuild` projenizi `-resultBundlePath` olmadan test ettiğinde, gerekli sonuç paketi dosyaları oluşturulmaz. `tuist inspect test` post-action'ı, testlerinizi analiz etmek için bu dosyalara ihtiyaç duyar.

### Git geçmişi {#git-history}

CI üzerinde Tuist, checkout'un commit geçmişini de yükler: commit SHA'ları, bunların üst commit'leri, commit tarihleri ve çalıştırmanın üzerinde olduğu branch ile pull request'in base branch'i. Hiçbir dosya içeriği, commit mesajı veya yazar yüklenmez. Bu, Tuist'e hangi commit'lerin varsayılan branch'inize geldiğini, örneğin bir merge queue'nun test ettiklerini söyler. Tuist, checkout'un zaten sahip olduğu geçmişi okur ve checkout base branch'e sahip olmadığında, uzak depodan en son commit'ini ister (`git ls-remote`). Kod kapsamı dışında, geçmişi getirmez. Kod kapsamı ile birlikte, bir pull request'in nereden dallandığını bulmak ve Tuist'in zaten sahip olduğu commit'lere ulaşmak için dosya içerikleri olmadan sığ bir checkout derinleştirilir, böylece bir commit hiçbir şekilde üzerinde durduğu üst commit olmadan yüklenmez.

| Değişken | Etki |
| --- | --- |
| `TUIST_GIT_UPLOAD_ENABLED=false` | Hiçbir Git geçmişini okumaz veya yüklemez. |
| `TUIST_GIT_UNSHALLOW_ENABLED=false` | Yalnızca checkout'u okur, remote ile iletişime geçmez. |
| `TUIST_GIT_BRANCH=<branch>` | Çalıştırmanın dalını, CI sağlayıcısının ve checkout'un atadığı isimlerden önce isimlendirir. Bunu, Tuist'in tanımadığı ve bir dal yerine doğrudan bir commit'i checkout eden CI sistemlerinde ayarlayın; aksi takdirde bu sistemlerdeki çalıştırmaların dal bilgisi olmaz. |
