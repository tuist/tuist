---
{
  "title": "Sürekli Entegrasyon (CI)",
  "titleTemplate": ":title · Otomatikleştir · Kılavuzlar · Tuist",
  "description": "Tuist'i CI iş akışlarınızda nasıl kullanacağınızı öğrenin."
}
---
# Sürekli Entegrasyon (CI) {#continuous-integration-ci}

Tuist komutlarını [sürekli entegrasyon](https://en.wikipedia.org/wiki/Continuous_integration) iş akışlarınızda çalıştırmak için Tuist'i CI ortamınıza kurmanız gerekir. 

Kimlik doğrulama isteğe bağlıdır, ancak <.localized_link href="/guides/features/cache">önbellek</.localized_link> gibi sunucu tarafı özellikleri kullanmak istiyorsanız gereklidir. Tuist kurulduktan sonra CI çalıştırmalarını kısaltmak ve maliyetlerini düşürmek için bkz. [Yavaş derlemeler](https://tuist.dev/solutions/slow-builds) ve [CI maliyetleri](https://tuist.dev/solutions/ci-costs).

Aşağıdaki bölümler, bunu farklı CI platformlarında nasıl yapacağınıza dair örnekler sunmaktadır. Struo, kendi yerel Tuist sağlayıcısı üzerinden bağlanır; Tuist CLI'ına ihtiyaç duymaz. Bkz. [Struo](#struo) bu iş akışı için.

## Struo {#struo}

<a id="once"></a>

<.localized_link href="/guides/get-started/struo-project">Struo ile başlayın</.localized_link> kılavuzundaki sağlayıcıyı ve önbellek bağlamasını commit edin. İş içinde Struo'yu kurmak için [Struo kurulum talimatlarını](https://struo.run/docs/guide/getting-started?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-ci), ardından önbelleğe alınabilir işleri çalıştırmadan önce kimlik doğrulaması yapın.

GitHub Actions ve CircleCI, headless OpenID Connect oturum açma işlemini destekler. Depoyu Tuist projenize <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC kimlik doğrulaması</.localized_link> sayfasında açıklandığı gibi bağlayın. GitHub Actions'ta identity-token izni verin:

```yaml
permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - uses: actions/checkout@v6
      - uses: jdx/mise-action@v2
      # Pin Struo in your repository's mise.toml.
      - run: struo auth login --provider tuist --no-browser
      - run: struo build MyTarget
      - run: struo test
```

Hedeflerinizin ihtiyaç duyduğu araç zincirlerini içeren bir işletim sistemi seçin. `MyTarget` yerine kendi hedefinizi yazın ve mevcut araç kurulum iş akışınız aracılığıyla Struo'yu sabitleyin. Oluşan oturum; iş sırasında önbellek erişimi, raporlama ve yapıt yayınlama için yeniden kullanılır.

Diğer sağlayıcılarda, `TUIST_TOKEN` değerini ihtiyaç duyduğunuz işlemler için yetkilendirilmiş bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> olarak ayarlayın. Bunu CI gizli bilgi deposunda saklayın, asla `struo.star` veya iş akışı kaynağında saklamayın. Bu belirteci kullanırken etkileşimli oturum açma adımı gerekmez.

Çoklu çalışan test paketleri için <.localized_link href="/guides/features/test-sharding/struo">Struo test parçalama</.localized_link> kılavuzunu izleyin. Uygulamaları yayınlamak için açık bir <.localized_link href="/guides/features/previews/struo">Struo önizleme yayınlama</.localized_link> adımı ekleyin. Sıradan derlemeler önizlemeleri dolaylı olarak yayınlamaz.

## Örnekler {#examples}

> [!WARNING]
> **Birden fazla iş çalıştıran kendi barındırdığınız Mac'ler**
>
> Bir iş `TUIST_TOKEN` değişkenini ayarladığında, `tuist setup cache` komutunun başlattığı hizmet bu token'ı tutar ve aynı macOS kullanıcısının diğer işleri bunu okuyabilir. Tuist 4.222.0'dan itibaren, kendi barındırdığınız GitHub Actions runner'larında hizmet iş sona erdiğinde durur; bu nedenle her işte `tuist setup cache` komutunu çalıştırın. Diğer sağlayıcılarda ve Tuist'in daha eski sürümlerinde, bu işlerin her birinin sonunda, başarısız olsalar bile `tuist teardown cache` komutunu çalıştırın. Bkz. <.localized_link href="/guides/features/cache/xcode-cache#persistent-runners">İşler arasında durumunu koruyan runner'lar</.localized_link>.

### GitHub Actions {#github-actions}

Üzerinde [GitHub Actions](https://docs.github.com/en/actions) , güvenli ve sır içermeyen kimlik doğrulama için <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC kimlik doğrulamasını</.localized_link> kullanabilirsiniz:

::: code-group
```yaml [OIDC (Mise)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist setup cache
```
```yaml [OIDC (Homebrew)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

permissions:
  id-token: write
  contents: read

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - run: brew install --formula tuist@x.y.z
      - run: tuist setup cache
```
```yaml [Account token (Mise)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

env:
  TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - uses: jdx/mise-action@v2
      - run: tuist setup cache
```
```yaml [Account token (Homebrew)]
name: Build Application
on:
  pull_request:
    branches:
      - main
  push:
    branches:
      - main

env:
  TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}

jobs:
  build:
    runs-on: macos-latest
    steps:
      - uses: actions/checkout@v4
      - run: brew install --formula tuist@x.y.z
      - run: tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **OIDC kurulumu**
>
> OIDC kimlik doğrulamasını kullanmadan önce <.localized_link href="/guides/integrations/gitforge/github">GitHub deponuzu</.localized_link> Tuist projenize bağlamanız gerekir. OIDC'nin çalışması için `permissions: id-token: write` izni gereklidir. Tuist 4.218.0'dan itibaren CLI, kimlik belirtecini ilk isteğinde değiştirir, bu nedenle iş akışının `tuist auth login` adımına ihtiyacı yoktur; daha eski sürümlerde, diğer Tuist komutlarından önce `tuist auth login` komutunu çalıştırın. Alternatif olarak, `TUIST_TOKEN` gizli anahtarıyla bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> kullanabilirsiniz.


> [!TIP]
> Ortamlar arasında Tuist sürümünü sabitlemek için Tuist projelerinizde `mise use --pin` kullanmanızı öneririz. Bu komut, Tuist sürümünü `mise.toml` dosyanızda sabitler.


### Xcode Cloud {#xcode-cloud}

İçinde [Xcode Cloud](https://developer.apple.com/xcode-cloud/), Xcode projelerini tek gerçek kaynak olarak kullandığı için bir [post-clone](https://developer.apple.com/documentation/xcode/writing-custom-build-scripts#Create-a-custom-build-script) betiği eklemeniz gerekir; bu betik Tuist'i kurar ve ihtiyacınız olan komutları çalıştırır, örneğin `tuist generate`:

::: code-group

```bash [Mise]
#!/bin/sh

# Mise installation taken from https://mise.jdx.dev/continuous-integration.html#xcode-cloud
curl https://mise.run | sh # Install Mise
export PATH="$HOME/.local/bin:$PATH"

mise install # Installs the version from mise.toml

# Runs the version of Tuist indicated in the mise.toml file
mise exec -- tuist install --path ../ # `--path` needed as this is run from within the `ci_scripts` directory
mise exec -- tuist generate -p ../ --no-open # `-p` needed as this is run from within the `ci_scripts` directory
```
```bash [Homebrew]
#!/bin/sh
brew install --formula tuist@x.y.z

tuist generate
```
<!-- -->
:::

> [!NOTE]
> **Kimlik Doğrulama**
>
> Xcode Cloud iş akışı ayarlarınızda `TUIST_TOKEN` ortam değişkenini ayarlayarak bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> kullanın.


### CircleCI {#circleci}

Üzerinde [CircleCI](https://circleci.com) , güvenli ve sır içermeyen kimlik doğrulama için <.localized_link href="/guides/server/authentication#oidc-tokens">OIDC kimlik doğrulamasını</.localized_link> kullanabilirsiniz:

::: code-group
```yaml [OIDC (Mise)]
version: 2.1
jobs:
  build:
    macos:
      xcode: "15.0.1"
    steps:
      - checkout
      - run:
          name: Install Mise
          command: |
            curl https://mise.jdx.dev/install.sh | sh
            echo 'export PATH="$HOME/.local/bin:$PATH"' >> $BASH_ENV
      - run:
          name: Install Tuist
          command: mise install
      - run:
          name: Build
          command: mise exec -- tuist setup cache
```
```yaml [Account token (Mise)]
version: 2.1
jobs:
  build:
    macos:
      xcode: "15.0.1"
    environment:
      TUIST_TOKEN: $TUIST_TOKEN
    steps:
      - checkout
      - run:
          name: Install Mise
          command: |
            curl https://mise.jdx.dev/install.sh | sh
            echo 'export PATH="$HOME/.local/bin:$PATH"' >> $BASH_ENV
      - run:
          name: Install Tuist
          command: mise install
      - run:
          name: Build
          command: mise exec -- tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **Kimlik Doğrulama**
>
> OIDC kimlik doğrulamasını kullanmadan önce, <.localized_link href="/guides/integrations/gitforge/github">GitHub deponuzu</.localized_link> Tuist projenize bağlamanız gerekir. CircleCI OIDC belirteçleri, Tuist'in projelerinize erişimi yetkilendirmek için kullandığı bağlı GitHub deponuzu içerir. Tuist 4.218.0'dan itibaren CLI, ilk isteğinde kimlik belirtecini değiştirir, bu nedenle `tuist auth login` adımına gerek yoktur; daha eski sürümlerde, diğer Tuist komutlarından önce `mise exec -- tuist auth login` komutunu çalıştırın. Alternatif olarak, `TUIST_TOKEN` ortam değişkeniyle bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> kullanabilirsiniz.


### Bitrise {#bitrise}

Üzerinde [Bitrise](https://bitrise.io) güvenli, gizli anahtarsız kimlik doğrulama için bir <.localized_link href="/guides/server/authentication#bitrise">Bitrise güven politikası</.localized_link> kullanabilirsiniz:

::: code-group
```yaml [OIDC (Mise)]
app:
  envs:
    - TUIST_OIDC_ACCOUNT: <account-handle>
workflows:
  build:
    steps:
      - git-clone@8: {}
      - script@1:
          title: Install Mise
          inputs:
            - content: |
                curl https://mise.jdx.dev/install.sh | sh
                echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
      - script@1:
          title: Install Tuist
          inputs:
            - content: mise install
      - get-identity-token@0:
          inputs:
          - audience: tuist
      - script@1:
          title: Build
          inputs:
            - content: mise exec -- tuist setup cache
```
```yaml [Account token (Mise)]
workflows:
  build:
    steps:
      - git-clone@8: {}
      - script@1:
          title: Install Mise
          inputs:
            - content: |
                curl https://mise.jdx.dev/install.sh | sh
                echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.bashrc
      - script@1:
          title: Install Tuist
          inputs:
            - content: mise install
      - script@1:
          title: Build
          inputs:
            - content: mise exec -- tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **Kimlik Doğrulama**
>
> OIDC kimlik doğrulamasını kullanmadan önce, Bitrise çalışma alanınızı veya uygulamanızı adlandıran bir <.localized_link href="/guides/server/authentication#bitrise">güven politikası</.localized_link> oluşturun ve `TUIST_OIDC_ACCOUNT` değişkenini Tuist hesap adınıza ayarlayın. Tuist, Bitrise derlemelerini belirteçlerinin adlandırdığı depoya göre yetkilendirmez, çünkü bunu bir Bitrise uygulamasının ayarları belirler. Tuist 4.218.0'dan itibaren CLI, ilk isteğinde kimlik belirtecini değiştirir, bu nedenle `tuist auth login` adımına gerek yoktur; önceki sürümlerde, diğer Tuist komutlarından önce `mise exec -- tuist auth login` komutunu çalıştırın. Alternatif olarak, `TUIST_TOKEN` ortam değişkeniyle bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> kullanabilirsiniz.


### Codemagic {#codemagic}

İçinde [Codemagic](https://codemagic.io), Tuist'i kurmak için iş akışınıza ek bir adım ekleyebilirsiniz:

::: code-group
```yaml [Mise]
workflows:
  build:
    name: Build
    max_build_duration: 30
    environment:
      xcode: 15.0.1
      vars:
        TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
    scripts:
      - name: Install Mise
        script: |
          curl https://mise.jdx.dev/install.sh | sh
          mise install # Installs the version from mise.toml
      - name: Build
        script: mise exec -- tuist setup cache
```
```yaml [Homebrew]
workflows:
  build:
    name: Build
    max_build_duration: 30
    environment:
      xcode: 15.0.1
      vars:
        TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
    scripts:
      - name: Install Tuist
        script: |
          brew install --formula tuist@x.y.z
      - name: Build
        script: tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **Kimlik Doğrulama**
>
> Bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> oluşturun ve onu `TUIST_TOKEN` adlı gizli bir ortam değişkeni olarak ekleyin.

### Appcircle {#appcircle}

İçinde [Appcircle](https://appcircle.io), yerleşik [Tuist Install](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-install) ve [Tuist Commands](https://docs.appcircle.io/workflows/ios-specific-workflow-steps/tuist-commands) iş akışı adımlarını kullanabilir veya bir **Özel Komut Dosyası** adımını **Git Clone** adımından sonra Tuist'i kendiniz kurmak için:

::: code-group
```bash [Mise]
cd $AC_REPOSITORY_DIR
curl https://mise.jdx.dev/install.sh | sh
export PATH="$HOME/.local/bin:$PATH"
mise install
mise exec -- tuist setup cache
```
```bash [Homebrew]
cd $AC_REPOSITORY_DIR
brew install --formula tuist@x.y.z
tuist setup cache
```
<!-- -->
:::

> [!NOTE]
> **İş akışı adımları**
>
> Tuist Install adımı Tuist'i Homebrew ile kurar ve `tuist generate` komutunu çalıştırır. Şu girdiyi **Tuist Sürümü** girdisiyle sürümü sabitleyin, ardından `tuist test` veya `tuist build` gibi komutları çalıştırmak için bir Tuist Commands adımı ekleyin.

> [!NOTE]
> **Kimlik Doğrulama**
>
> Bir <.localized_link href="/guides/server/authentication#account-tokens">hesap belirteci</.localized_link> oluşturun, `TUIST_TOKEN` adlı bir değişken olarak bir [ortam değişkeni grubuna](https://docs.appcircle.io/build/build-environment-variables), ve derleme yapılandırmanızda bu grubu seçin. Değişkeni kilit simgesiyle gizli olarak işaretleyin.

## xcodebuild çıktı biçimlendirme {#xcodebuild-output-formatting}

`tuist build`, `tuist test`, `tuist xcodebuild build` ve `tuist xcodebuild test`, `xcodebuild` çıktısını [xcbeautify](https://github.com/cpisciotta/xcbeautify), bu nedenle bu komutları kendiniz xcbeautify üzerinden pipe etmenize gerek yoktur. `GITHUB_ACTIONS` ortam değişkeni aracılığıyla algılanan GitHub Actions üzerinde Tuist, xcbeautify'ın GitHub Actions oluşturucuyu kullanır; bu oluşturucu derleyici uyarılarını, hatalarını ve test hatalarını çalışma özeti ve çekme isteği üzerinde ek açıklamalar olarak gösterir. Diğer her yerde, çıktı pipe edilmediği veya `NO_COLOR` ayarlanmadığı sürece renkli olan terminal oluşturucusunu kullanır.

`xcodebuild`'ın biçimlendirilmemiş çıktısını yazdırmak için `--verbose` parametresini kullanın; örneğin bir derleme net bir hata vermeden başarısız olduğunda.

Bir iş `xcodebuild`'i Tuist üzerinden değil de doğrudan çağırıyorsa, kendiniz xcbeautify üzerinden pipe edin ve başarısız olan bir derlemenin adımı yine de başarısız yapması için `pipefail` ayarlayın:

```bash
set -o pipefail
xcodebuild test -scheme App | xcbeautify --renderer github-actions
```

## Çalıştırma raporu {#run-report}

Tuist bir çalıştırmayı yüklediğinde, pano URL'leri günlüklere yazdırılır. Günlükleri taramadan bu URL'lere erişmek için - örneğin bir iş başarısız olduğunda test raporu bağlantısını Slack'te paylaşmak veya bir çalıştırmayı kendi araçlarınıza aktarmak için - `--run-report-path` değerini `tuist test` olarak geçirin (veya `TUIST_RUN_REPORT_PATH` ayarlayın), `tuist xcodebuild test` veya `tuist xcodebuild build`. Tuist, çalıştırma yüklendikten sonra bu yola bir JSON raporu yazar:

```json
{
  "runId": "0193f8c1-...",
  "status": "success",
  "runURL": "https://tuist.dev/acme/app/runs/0193f8c1-...",
  "testRunURL": "https://tuist.dev/acme/app/tests/test-runs/...",
  "buildRunURL": "https://tuist.dev/acme/app/builds/build-runs/...",
  "testRuns": [
    {
      "scheme": "App",
      "succeeded": true,
      "totalTests": 42,
      "skippedTests": 0,
      "ranTests": 42,
      "failedTestNames": [],
      "ranTestModules": 3,
      "skippedTestModules": 5
    }
  ],
  "buildRuns": [
    { "scheme": "App", "succeeded": true, "durationInSeconds": 12.3 }
  ]
}
```

| Alan | Tür | Açıklama |
| - | - | - |
| `runId` | string | Çalıştırmanın benzersiz tanımlayıcısı. |
| `status` | string | `"success"` veya `"failure"`. |
| `runURL` | string | Çalıştırma için pano URL'si. Her zaman mevcuttur. |
| `testRunURL` | string? | Test çalıştırması için pano URL'si; komut testleri çalıştırdığında mevcuttur. |
| `buildRunURL` | string? | Derleme çalıştırması için pano URL'si; komut derleme yaptığında mevcuttur. |
| `testRuns` | array | Şema başına test sonuçları: `scheme`, `succeeded`, `totalTests`, `skippedTests`, `ranTests`, `failedTestNames`, , `ranTestModules` ve `skippedTestModules`. Test sayıları test senaryolarıdır ve `skippedTests`, sonuç paketinin atlanmış olarak bildirdiklerini sayar. `skippedTestModules`, <.localized_link href="/guides/features/selective-testing">seçici test</.localized_link> tarafından atlanan test modüllerini sayar ve seçici test uygulanmadığında veya çalıştırma bir test parçası olduğunda atlanır. |
| `buildRuns` | array | Şema başına derleme sonuçları: `scheme`, `succeeded`, `durationInSeconds`. |

, `testRunURL` ve `buildRunURL` bağımsızdır: hem derleme yapan hem de test yapan bir komut her ikisini de yazar; oysa günlükler bunu yapamaz, çünkü çalışma başına yalnızca bir URL yazdırırlar.

> [!NOTE]
> **Rapor ne zaman yazılır**
>
> Rapor yalnızca sunucuya yüklenen çalıştırmalar için yazılır; bu da kimlik doğrulama gerektirir ve CI üzerinde otomatik olarak gerçekleşir. Yol, her çalıştırmanın başında temizlenir, bu nedenle rapor oluşturmayan bir çalıştırma, önceki bir çalıştırmadan kalan eski bir rapor yerine geride hiçbir şey bırakmaz.

GitLab CI üzerinde yaygın bir kullanım, daha sonraki işlere bir URL'yi bir [`dotenv` raporu](https://docs.gitlab.com/ci/yaml/artifacts_reports/#artifactsreportsdotenv):

```yaml
test:
  script:
    - tuist test --run-report-path tuist-run.json
    - echo "TUIST_TEST_RUN_URL=$(jq -r '.testRunURL // empty' tuist-run.json)" >> run.env
  artifacts:
    reports:
      dotenv: run.env
```
