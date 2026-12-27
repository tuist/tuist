---
{
  "title": "e2e",
  "titleTemplate": ":title · Песочницы · Возможности · Руководства · Tuist",
  "description": "Запускайте e2e-тесты и проверки iOS под управлением агентов из Linux или macOS на удаленных симуляторах iOS в песочницах Tuist Mac."
}
---
# e2e {#e2e}

Запуск [e2e](https://e2e.com/docs) с рабочей станции Linux или macOS или CI-раннера, пока ваше приложение iOS работает на симуляторе в <.localized_link href="/guides/features/sandboxes">песочнице Mac</.localized_link> Tuist. Используйте ту же цель для автоматизированных тестов и для агента, которому нужно проверять, нажимать или захватывать экран приложения через MCP-сервер e2e.

## Установка и аутентификация {#install}

Вам потребуется Node.js версии 22.22.3 или новее в ветке 22.x, либо Node.js 24.8 или новее, а также Tuist CLI с командой `tuist sandbox port-forward`, доступной в вашем `PATH`.

```bash
npm install -D @tuist/e2e@^0.1.0 @e2e-dev/mobile@^0.13.1 e2e@^0.26.1

tuist auth login
export TUIST_ACCOUNT_HANDLE=my-account
```

В CI установите `TUIST_TOKEN` из сохраненного <.localized_link href="/guides/server/authentication#account-tokens">токена учетной записи</.localized_link> с областью действия `account:sandboxes:write` вместо интерактивного входа.

## Запуск теста на iOS {#test}

Создайте `e2e.config.ts` с целью iOS, которая открывает приложение «Настройки» симулятора:

```ts
import { mobile } from "@e2e-dev/mobile"
import { tuistSimulators } from "@tuist/e2e"

export default {
  workers: 1,
  cleanupTimeout: 60_000,
  targets: [{
    name: "ios",
    engine: mobile({ platform: "ios", device: tuistSimulators() }),
    app: { bundleId: "com.apple.Preferences" },
  }],
}
```

Сохраните этот дымовой тест как `tests/settings.e2e.ts`:

```ts
import { test } from "@e2e-dev/mobile"
import { expect } from "e2e"

test("opens iOS Settings", async ({ app, device }) => {
  await app.open()
  expect((await device.foregroundApp()).bundleId).toBe("com.apple.Preferences")
  await app.screenshot()
})
```

```bash
npx e2e run --target ios
```

Чтобы протестировать собственное приложение, замените `app` на `{ appPath: "./artifacts/MyApp.app" }`. Сначала соберите приложение для симулятора iOS на Apple silicon. Адаптер устанавливает пакет `.app`; он не компилирует приложение и не устанавливает `.ipa`, собранный для физического устройства.

## Предоставление агенту доступа к симулятору {#mcp}

Зарегистрируйте `npx e2e mcp --target ios` как stdio MCP-сервер в вашем агенте, установив его рабочий каталог в папку, содержащую `e2e.config.ts`. Попросите агента открыть сессию `ios`, наблюдать за приложением, нажать на видимый элемент управления и сделать снимок экрана. Закройте сессию по завершении.

## Жизненный цикл симулятора и песочницы {#lifecycle}

По умолчанию адаптер использует Xcode 26.6, iOS 26.5 и iPhone 17 Pro. Чтобы изменить их, передайте `xcode`, `runtime` и `device` в `tuistSimulators()` с совместимой версией Xcode и идентификаторами среды выполнения CoreSimulator и типа устройства.

Каждый воркер или MCP-сессия выделяет оплачиваемую песочницу Mac и подключается через аутентифицированный туннель. Адаптер удаляет песочницу при завершении. Если клиент завершает работу до очистки, для песочницы действует ограничение времени выполнения в 30 минут. Адаптер поддерживает только симуляторы iOS.
