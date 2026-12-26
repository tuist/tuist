---
{
  "title": "Кэш сборок Gradle: настройка удаленного кэша для CI и команды",
  "titleTemplate": ":title · Tuist",
  "description": "Настройте удаленный кэш сборок Gradle с помощью плагина Tuist и параметра org.gradle.caching=true, чтобы CI и разработчики повторно использовали результаты задач вместо их повторного выполнения."
}
---
# Кэш сборок Gradle {#gradle-cache}

Tuist - это удаленный кэш сборок Gradle: его плагин Gradle подключает [встроенный кэш сборок Gradle](https://docs.gradle.org/current/userguide/build_cache.html) к общему серверу, благодаря чему CI и компьютеры всех разработчиков повторно используют результаты задач вместо их повторного выполнения. Если результаты задачи уже находятся в кэше, Gradle пропускает ее выполнение и загружает результат из Tuist, экономя время сборки в команде и средах CI. О других возможностях, которые Tuist добавляет в сборки Gradle, таких как аналитика сборок и тестов, см. [Gradle с Tuist](https://tuist.dev/build-systems/gradle); если вы сравниваете его с Develocity, см. [Develocity и Tuist](https://tuist.dev/compare/develocity). О том, чем локальный и удаленный кэши сборок Gradle отличаются от проверок актуальности и кэша конфигурации, см. <.localized_link href="/references/concepts/build-cache#gradle">Что такое кэш сборок?</.localized_link>. Чтобы узнать, какую часть медленной сборки устраняет кэш и что нужно исправить в проекте в первую очередь, см. [Медленные сборки](https://tuist.dev/solutions/slow-builds).

После установки <.localized_link href="/guides/install-gradle-plugin">плагина Tuist для Gradle</.localized_link> вам также необходимо включить кэш сборок Gradle в вашем `gradle.properties` файле:

```properties
org.gradle.caching=true
```

Без этого Gradle не активирует свою подсистему кэширования сборок, даже если удаленный кэш настроен, и все задачи будут выполняться без попадания в кэш или его заполнения. После включения Gradle будет использовать Tuist в качестве удаленного кэша сборок, загружая кэшированные результаты задач при попадании в кэш и выгружая их после выполнения задач.

## Политика выгрузки в кэш {#cache-upload-policy}

По умолчанию плагин как загружает, так и выгружает артефакты в удаленный кэш. Вы можете управлять выгрузками с помощью параметра `push` в блоке `buildCache` :

```kotlin
tuist {
    buildCache {
        push = false // read-only mode
    }
}
```

Распространенный подход заключается в выгрузке артефактов только из CI, где сборки воспроизводимы, при этом локальные среды остаются в режиме только для чтения:

```kotlin
tuist {
    buildCache {
        push = System.getenv("CI") != null
    }
}
```

При такой настройке локальные сборки используют кэшированные артефакты без их выгрузки, а сборки в CI заполняют кэш для остальной команды.

## Непрерывная интеграция {#continuous-integration}

Для сред CI выполните аутентификацию, используя один из методов из <.localized_link href="/guides/server/authentication#continuous-integration">руководства по аутентификации</.localized_link>. В GitHub Actions и CircleCI, а также в Bitrise с <.localized_link href="/guides/server/authentication#bitrise">политикой доверия</.localized_link>, плагин самостоятельно обменивает OIDC-токен провайдера CI, поэтому достаточно `permissions: id-token: write` в GitHub Actions, а секрет `TUIST_TOKEN` или Tuist CLI не требуются. Пример рабочего процесса см. в разделе <.localized_link href="/guides/install-gradle-plugin#authenticate">Аутентификация команды и непрерывной интеграции</.localized_link>.
См. <.localized_link href="/guides/integrations/continuous-integration">руководство по непрерывной интеграции</.localized_link> для примеров CI для конкретных провайдеров.

### Отключение локального кэша сборок {#disabling-the-local-build-cache}

Gradle ведет как локальный, так и удаленный кэш сборок. Локальный кэш сборок хранит результаты задач на диске в `~/.gradle/caches/build-cache-1`.

Когда Tuist настроен как удаленный кэш сборок, рекомендуется отключить локальный кэш сборок в CI. Это позволяет избежать хранения избыточных артефактов на раннерах CI и гарантирует, что сборки всегда заполняют удаленный кэш новыми записями для остальной команды.

Отключите локальный кэш сборок Gradle в CI в вашем `settings.gradle.kts`:

```kotlin
buildCache {
    local {
        isEnabled = System.getenv("CI") == null
    }
}
```

Это сохраняет локальный кэш сборок доступным для локальной разработки, отключая его в CI, где удаленный кэш Tuist берет на себя обмен артефактами.

## Справочник по конфигурации {#configuration-reference}

Блок `buildCache` поддерживает:

| Параметр | Тип | По умолчанию | Описание |
| --- | --- | --- | --- |
| `enabled` | `Boolean` | `true` | Включен ли удаленный кэш сборок. |
| `push` | `Boolean` | `true` | Загружать ли выходные данные задач в удаленный кэш. |
| `allowInsecureProtocol` | `Boolean` | `false` | Разрешать ли небезопасные HTTP-соединения. |
