---
{
  "title": "Превью из Bazel",
  "titleTemplate": ":title · Превью · Tuist",
  "description": "Публикация приложений Android, приложений Apple и инструментов командной строки в виде превью из Bazel."
}
---
# Превью из Bazel

Публикуйте APK Android, приложения для симулятора Apple и macOS, а также инструменты командной строки из существующих таргетов Bazel. Добавьте таргет превью для каждого артефакта, которым хотите поделиться; ваши обычные сборки останутся неизменными.

## Настройка

Добавьте [`rules_tuist` из репозитория Tuist](https://github.com/tuist/tuist/tree/main/bazel) в `MODULE.bazel`, зафиксировав нужный коммит:

```starlark
bazel_dep(name = "rules_tuist")

git_override(
    module_name = "rules_tuist",
    remote = "https://github.com/tuist/tuist.git",
    commit = "FULL_COMMIT_SHA",
    strip_prefix = "bazel",
)
```

Сохраните существующие таргеты приложений, нативные SDK и настройки подписи. Bazel предоставляет инструменты для публикации.

Выполните вход прямо из Bazel:

```bash
bazel run @rules_tuist//:login
```

Здесь используются те же учетные данные, что и в CLI Tuist и плагине Gradle; подойдет и уже выполненная авторизация. В CI используйте `TUIST_TOKEN` или запустите таргет входа с <.localized_link href="/guides/integrations/continuous-integration">OIDC-аутентификацией</.localized_link> Tuist. Никогда не добавляйте учетные данные в файлы BUILD или атрибуты правил. Передайте `-- --url https://tuist.example.com`, чтобы выполнить вход в самостоятельно размещенный экземпляр.

Загрузите в `BUILD.bazel` только тот адаптер, который вам нужен:

```starlark
load("@rules_tuist//:android.bzl", "android_preview")

android_preview(name = "preview_android", app = ":android_app")
```

Для приложений Apple:

```starlark
load("@rules_tuist//:apple.bzl", "apple_preview")

apple_preview(name = "preview_ios", app = ":ios_app")
apple_preview(name = "preview_macos", app = ":macos_app")
```

Для исполняемых таргетов, таких как `cc_binary`:

```starlark
load("@rules_tuist//:executable.bzl", "executable_preview")

executable_preview(name = "preview_cli", binary = ":my_tool")
```

Превью исполняемого файла включает объявленные runtime-файлы таргета. Объявите библиотеки и ресурсы, необходимые вашему инструменту, в его Bazel-таргете и используйте пути, которые работают за пределами каталога сборки.

## Сборка и публикация

```bash
bazel run //:preview_android -- \
  --publish --project acme/app --track review
bazel run //:preview_ios --platforms=//platforms:ios_simulator -- \
  --publish --project acme/app --track review
bazel run //:preview_macos -- --publish --project acme/app --track review
bazel run //:preview_cli -- --publish --project acme/app --track review
```

Замените метки платформы приложения и симулятора на свои. Передайте `--url` для собственного хоста Tuist и `--revision`, чтобы связать публикацию с коммитом Git.

Передайте `--publish --project account/project`, чтобы поделиться успешной сборкой. Без `--publish` или с `--no-publish` ничего не загружается и вход не требуется. Обычная команда `bazel build` никогда не публикует, включая попадания в кэш. `tuist bazel setup` включает кэширование и аналитику, но не публикацию.

## Поддерживаемые артефакты

- **Android:** подписанные APK приложений, включая debug-сборки. Установите build-tools и command-line tools из Android SDK и задайте `ANDROID_HOME` или `ANDROID_SDK_ROOT`. Тестовые APK и Android App Bundles не поддерживаются.
- **Apple:** приложения для симулятора и macOS с ad-hoc подписью, собранные и проверенные в macOS. Сборки для физических устройств, фреймворки, расширения и тесты не поддерживаются. Используйте архивный вывод вместо экспериментальных архивов дерева.
- **Инструменты командной строки:** исполняемые файлы macOS или Linux для arm64 или x86_64, включая универсальные бинарные файлы macOS. Скрипты требуют shebang и наличия интерпретатора в системе получателя. Объявите зависимости времени выполнения в своем таргете; Tuist не устанавливает отсутствующие библиотеки или среды выполнения языков.

## Повторное использование кэша, сбои и хранение

Повторная публикация использует существующее превью без повторной загрузки, даже если Bazel восстанавливает сборку из кэша. Изменение артефакта, трека или ревизии создает новую публикацию. Сбой загрузки приводит к ошибке команды; вы можете запустить её повторно, чтобы проверить, завершилась ли публикация, прежде чем пытаться снова.

Команда выводит ссылку на превью вашего проекта, где обработка может занять некоторое время. Превью используют видимость проекта по умолчанию.

Публикации артефактов истекают через 30 дней в облачной версии Tuist. В самостоятельно размещенных экземплярах используется `TUIST_APP_PREVIEW_RETENTION_DAYS`; если переменная не задана, срок действия для этой категории отключается. Истекшие записи публикаций нельзя восстановить, повторив ту же команду.

См. <.localized_link href="/guides/features/previews#run-a-preview">Запуск превью</.localized_link> для запуска опубликованных сборок, управления доступом, треками и бейджами для README.

## Превью Apple

Информацию о превью для симулятора Apple и macOS см. в <.localized_link href="/guides/features/previews/run/macos">инструкциях по сопутствующему приложению Tuist для macOS</.localized_link>. Они не изменяют требования Bazel к допустимости приложений или подписи.

## Связанные рабочие процессы {#publish-from-once}

Для существующих интеграций Struo доступно отдельное <.localized_link href="/guides/features/previews/struo">руководство по публикации артефактов</.localized_link>". Оба рабочих процесса отделяют публикацию от выполнения кэшированного графа."]
