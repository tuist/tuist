---
{
  "title": "Нестабильные тесты в Xcode",
  "titleTemplate": ":title · Нестабильные тесты · Аналитика тестов · Возможности · Руководства · Tuist",
  "description": "Обнаруживайте, управляйте и помещайте в карантин нестабильные тесты в проектах Xcode с помощью Tuist."
}
---
# Нестабильные тесты в Xcode {#xcode-flaky-tests}

> [!IMPORTANT]
> **Требования**
>
> - <.localized_link href="/guides/features/test-insights/xcode">Аналитика тестов Xcode</.localized_link> настроена. Tuist обнаруживает нестабильные тесты по событиям аналитики тестов, которые загружаются при каждом запуске тестов.

<!-- @snippet: ./_intro -->

![Страница нестабильных тестов](/images/guides/features/test-insights/flaky-tests-page.png)

## Как работает обнаружение нестабильных тестов {#how-it-works}

Tuist обнаруживает нестабильные тесты двумя способами:

### Повторные запуски тестов {#test-retries}

При запуске тестов с функцией повторных попыток Tuist анализирует результаты каждой попытки. Если тест завершается с ошибкой в одних попытках, но проходит в других, он помечается как нестабильный.

Передавайте `-retry-tests-on-failure` или `-test-iterations` через `tuist xcodebuild test`:

```sh
tuist xcodebuild test \
  -scheme MyScheme \
  -retry-tests-on-failure \
  -test-iterations 3
```

![Подробности о нестабильном тест-кейсе](/images/guides/features/test-insights/flaky-test-case-detail.png)

<!-- @snippet: ./_xcode-cross-run -->

<!-- @snippet: ./_managing -->

## Помещение нестабильных тестов в карантин {#quarantining}

<!-- @snippet: ./_quarantine-intro -->

Тест в карантине находится в одном из двух режимов:

- **Игнорируемый**: тест по-прежнему запускается, но `tuist xcodebuild test` скрывает сбой. Сбои по-прежнему поступают в детектор нестабильных тестов, поэтому вы можете продолжать следить за тестом, не ломая сборку. Выберите этот режим для теста, который вы активно исследуете.
- **Пропускаемый**: xcodebuild получает `-skip-testing <identifier>`, поэтому тест никогда не запускается. Он не дает новых результатов и исчезает с панели мониторинга нестабильных тестов, пока вы не включите его снова. Выберите этот режим, когда тест сломан, работает медленно или настолько постоянно нестабилен, что его запуск просто тратит минуты CI.

<!-- @snippet: ./_quarantined-passing -->

### Запуск тестов {#running-tests}

`tuist xcodebuild test` — это прозрачная обертка, которая автоматически поддерживает оба режима. Используйте её так же, как вызывали бы xcodebuild:

```sh
tuist xcodebuild test -scheme MyScheme
```

Пропускаемые тесты добавляются к вашему вызову xcodebuild как `-skip-testing <identifier>` и никогда не запускаются. Игнорируемые тесты запускаются нормально; если они завершаются с ошибкой, сбой скрывается в итоговом статусе сборки.

#### Обход карантина {#bypassing-quarantine}

`tuist xcodebuild test` принимает `--skip-quarantine` для запуска всего, включая игнорируемые и пропускаемые тесты:

```sh
tuist xcodebuild test --skip-quarantine -scheme MyScheme
```

#### Прямой вызов xcodebuild {#calling-xcodebuild-directly}

Если вы не можете использовать `tuist xcodebuild test`, самостоятельно разверните тесты в карантине в аргументы `-skip-testing` с помощью `tuist test case list`:

```sh
xcodebuild test \
  -scheme MyScheme \
  $(tuist test case list --quarantined --skip-testing)
```

Это безопасное поведение по умолчанию вне `tuist xcodebuild test`: скрытие сбоев для игнорируемых тестов происходит только при использовании этой команды, поэтому пропуск обоих режимов позволяет избежать ложных сбоев в CI. Если вам нужен более тонкий контроль, используйте `tuist xcodebuild test`.

## Стресс-тестирование новых тестов {#stress-testing-new-tests}

<!-- @snippet: ./_stress-intro -->

Тест-кейс считается новым, если он не запускался в CI за последние 90 дней в ветке по умолчанию проекта или в коммите, который с тех пор был в неё влит. При использовании очереди слияния тест-кейс, запущенный очередью, становится известен после попадания коммита очереди в ветку, и остается новым, если очередь его отбрасывает. Коммиты сопоставляются через <.localized_link href="/guides/features/test-insights/xcode#git-history">историю Git</.localized_link>, которую Tuist собирает в CI.

<!-- @snippet: ./_stress-modes -->

Передайте его перед аргументами прозрачной передачи или установите `TUIST_TEST_STRESS_NEW_TESTS`, чтобы изменять режим для каждого канала CI:

```sh
tuist xcodebuild test --stress-new-tests report -scheme MyScheme
```

<!-- @snippet: ./_stress-reruns -->

Повторные запуски используют то, что было собрано при первом проходе.

<!-- @snippet: ./_stress-skipped -->

<!-- @snippet: ./_slack -->

<!-- @snippet: ./_querying -->
