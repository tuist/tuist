---
{
  "title": "Непрерывная интеграция",
  "titleTemplate": ":title · Swift · Реестры пакетов · Возможности · Руководства · Tuist",
  "description": "Узнайте, как использовать Tuist Registry в непрерывной интеграции."
}
---
# Непрерывная интеграция (CI) {#continuous-integration-ci}

Реестр работает в CI сразу, без какой-либо дополнительной настройки аутентификации. По умолчанию для неаутентифицированных запросов действует ограничение скорости **1 000 запросов в минуту** на один IP-адрес.

Если вам требуется более высокий лимит в **20 000 запросов в минуту**, вы можете пройти аутентификацию, выполнив `tuist registry login`. Для этого необходимо установить переменную окружения `TUIST_TOKEN`. Токен аккаунта можно создать, следуя <.localized_link href="/guides/server/authentication#account-tokens">руководству по аутентификации</.localized_link>..

> [!NOTE]
> Приведенная ниже настройка связки ключей требуется только если вы используете `tuist registry login` для получения более высоких лимитов скорости. В большинстве случаев стандартного неаутентифицированного лимита достаточно, и этот шаг можно полностью пропустить.
>
> Кроме того, создание новой предварительно разблокированной связки ключей необходимо только при использовании интеграции пакетов с Xcode.


Поскольку `tuist registry login` сохраняет учетные данные в связке ключей, необходимо убедиться, что к связке ключей можно получить доступ в среде CI. Обратите внимание, что некоторые провайдеры CI или инструменты автоматизации, такие как [Fastlane](https://fastlane.tools/) уже создают временную связку ключей или предоставляют встроенный способ ее создания. Тем не менее, вы также можете создать ее, добавив пользовательский шаг со следующим кодом:
```bash
TMP_DIRECTORY=$(mktemp -d)
KEYCHAIN_PATH=$TMP_DIRECTORY/keychain.keychain
KEYCHAIN_PASSWORD=$(uuidgen)
security create-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
security set-keychain-settings -lut 21600 $KEYCHAIN_PATH
security default-keychain -s $KEYCHAIN_PATH
security unlock-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
```

Убедитесь, что ваша стандартная связка ключей создана и разблокирована _до_ выполнения `tuist registry login`.

## Инкрементное разрешение зависимостей в разных средах {#incremental-resolution-across-environments}

Чистые и холодные разрешения зависимостей выполняются немного быстрее с нашим реестром, а еще большего ускорения можно достичь, если сохранять разрешенные зависимости между сборками в CI. Обратите внимание, что благодаря реестру размер каталога, который необходимо сохранять и восстанавливать, намного меньше, чем без реестра, что занимает значительно меньше времени.
Чтобы кэшировать зависимости при использовании стандартной интеграции пакетов Xcode, лучше всего указать собственный `clonedSourcePackagesDirPath` при разрешении зависимостей через `xcodebuild`. Это можно сделать, добавив следующее в файл `Tuist.swift`:

```swift
import ProjectDescription

let tuist = Tuist(
    project: .tuist(
        generationOptions: .options(
            additionalPackageResolutionArguments: ["-clonedSourcePackagesDirPath", ".build"]
        )
    )
)
```

Кроме того, вам нужно будет найти путь к файлу `Package.resolved`. Вы можете получить путь, выполнив команду `ls **/Package.resolved`. Путь должен выглядеть примерно так: `App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.

Для пакетов Swift и интеграции на основе XcodeProj можно использовать стандартный каталог `.build`, который находится либо в корне проекта, либо в каталоге `Tuist`. Убедитесь, что путь указан правильно при настройке конвейера.

Вот пример рабочего процесса для GitHub Actions по разрешению и кэшированию зависимостей при использовании стандартной интеграции пакетов Xcode:
```yaml
- name: Restore cache
  id: cache-restore
  uses: actions/cache/restore@v4
  with:
    path: .build
    key: ${{ runner.os }}-${{ hashFiles('App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved') }}
- name: Resolve dependencies
  if: steps.cache-restore.outputs.cache-hit != 'true'
  run: xcodebuild -resolvePackageDependencies -clonedSourcePackagesDirPath .build
- name: Save cache
  id: cache-save
  uses: actions/cache/save@v4
  with:
    path: .build
    key: ${{ steps.cache-restore.outputs.cache-primary-key }}
```
