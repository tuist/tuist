---
{
  "title": "Кэш Struo",
  "titleTemplate": ":title · Кэш · Возможности · Руководства · Tuist",
  "description": "Делитесь результатами действий Struo между компьютерами разработчиков и CI с помощью удаленного кэша Tuist."
}
---
# Кэш Struo {#struo-cache}

<a id="once-cache"></a>

Struo может повторно использовать результаты локально, но локальный кэш разработчика недоступен его коллегам или новому воркеру CI. Tuist предоставляет общий удаленный кэш, чтобы одинаковая работа выполнялась только на одной машине.

## Настройка {#setup}

Пройдите руководство <.localized_link href="/guides/get-started/struo-project#connect-the-project">Начало работы со Struo</.localized_link>, затем проверьте привязку кэша в `struo.star` в корне вашего репозитория:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(cache = {"provider": "tuist"})
```

Аутентифицируйтесь с помощью `struo auth login --provider tuist`. Исполняемый файл Tuist или дополнительный плагин кэша не требуются. Один и тот же провайдер поддерживает [кэшируемые скрипты](https://struo.run/docs/guide/scripted/caching?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache) и [цели графа](https://struo.run/docs/guide/graph?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache).

Повторно можно использовать только ту работу, которая объявлена кэшируемой в Struo. Укажите входные данные, выходные данные и окружение, от которых зависит работа; настройка удаленного кэша не делает произвольную команду воспроизводимой.

## Проверка совместного использования {#verify-shared-reuse}

Запустите один и тот же кэшируемый скрипт или цель графа на двух машинах с одинаковыми входными данными и конфигурацией:

```bash
struo build MyApplication
```

Первая машина заполняет общий кэш. На второй машине, в локальном кэше которой еще нет этого результата, попадание в кэш и восстановленные выходные данные подтверждают удаленное переиспользование. Повторение команды только на первой машине может продемонстрировать локальное попадание, а не то, что результат был предоставлен Tuist.

## Анализ активности кэша {#inspect-cache-activity}

Откройте **Struo Cache** в вашем проекте Tuist, чтобы отслеживать попадания в кэш действий, передачи, задержки и пропускную способность. Откройте **Cache** запуска, чтобы просмотреть зарегистрированные решения по действиям и активность объектов контента.

Результаты действий и объекты контента отвечают на разные вопросы: отсутствие результата действия означает, что Struo должен выполнить работу, тогда как запрос объекта контента передает входные или выходные данные. Не следует считать загрузку блоба выполненным действием или попаданием в кэш действий.

Информацию о графе действий запуска и структурированных ошибках см. в разделе <.localized_link href="/guides/features/build-insights/struo">Insights сборки Struo</.localized_link>.

## Непрерывная интеграция {#continuous-integration}

Используйте `TUIST_TOKEN` или headless OIDC-вход Struo, как описано в разделе <.localized_link href="/guides/integrations/continuous-integration#struo">Struo в непрерывной интеграции</.localized_link>. Не храните учетные данные в `struo.star`.

Политика <.localized_link href="/guides/features/cache#restrict-uploads-to-ci">загрузки кэша аккаунта</.localized_link> определяет, кто может публиковать результаты. Разработчик с правами только на чтение может использовать записи, созданные в CI, не становясь при этом автором кэша.

См. [Интеграция Struo с Tuist](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-cache#connection-recovery) информацию о повторных попытках подключения и устранении неполадок. Повторные попытки не делают прерванные загрузки возобновляемыми.
