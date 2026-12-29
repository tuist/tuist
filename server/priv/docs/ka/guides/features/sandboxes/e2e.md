---
{
  "title": "e2e",
  "titleTemplate": ":title · სენდბოქსები · ფუნქციები · სახელმძღვანელოები · Tuist",
  "description": "e2e ტესტების და აგენტებით მართული iOS შემოწმებების გაშვება Linux-დან ან macOS-დან, Tuist Mac სენდბოქსებში არსებულ დისტანციურ iOS სიმულატორებზე."
}
---
# e2e {#e2e}

გაშვება [e2e](https://e2e.com/docs) Linux-დან ან macOS სამუშაო სადგურიდან ან CI runner-იდან, სანამ თქვენი iOS აპლიკაცია გაშვებულია Tuist <.localized_link href="/guides/features/sandboxes">Mac სენდბოქსში</.localized_link> არსებულ სიმულატორზე. გამოიყენეთ იგივე სამიზნე ავტომატიზებული ტესტებისთვის და აგენტისთვის, რომელსაც სჭირდება აპლიკაციის ინსპექტირება, შეხება ან გადაღება e2e-ის MCP სერვერის მეშვეობით.

## ინსტალაცია და ავთენტიფიკაცია {#install}

გესაჭიროებათ Node.js 22.22.3 ან უფრო ახალი ვერსია 22.x ხაზზე, ან Node.js 24.8 ან უფრო ახალი, ასევე Tuist CLI, რომლის `tuist sandbox port-forward` ბრძანებაც ხელმისაწვდომი უნდა იყოს თქვენს `PATH`-ზე.

```bash
npm install -D @tuist/e2e@^0.1.0 @e2e-dev/mobile@^0.13.1 e2e@^0.26.1

tuist auth login
export TUIST_ACCOUNT_HANDLE=my-account
```

CI გარემოში, დააყენეთ `TUIST_TOKEN` შენახული <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენიდან</.localized_link> `account:sandboxes:write` სკოპით, ინტერაქტიული შესვლის ნაცვლად.

## iOS-ზე ტესტის გაშვება {#test}

შექმენით `e2e.config.ts` iOS სამიზნით, რომელიც ხსნის სიმულატორის Settings აპლიკაციას:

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

შეინახეთ ეს smoke ტესტი, როგორც `tests/settings.e2e.ts`:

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

თქვენი აპლიკაციის ტესტირებისთვის, ჩაანაცვლეთ `app` ობიექტით `{ appPath: "./artifacts/MyApp.app" }`. ჯერ ააგეთ აპლიკაცია Apple silicon iOS სიმულატორისთვის. ადაპტერი აინსტალირებს `.app` ბანდლს; ის არ აკომპილირებს აპლიკაციას და არ აინსტალირებს ფიზიკური მოწყობილობისთვის აგებულ `.ipa` ფაილს.

## აგენტისთვის სიმულატორზე წვდომის მინიჭება {#mcp}

დაარეგისტრირეთ `npx e2e mcp --target ios`, როგორც stdio MCP სერვერი თქვენს აგენტში, სამუშაო დირექტორიით მითითებული `e2e.config.ts`-ის შემცველ საქაღალდეზე. სთხოვეთ აგენტს გახსნას `ios` სესია, დააკვირდეს აპლიკაციას, შეეხოს ხილულ კონტროლს და გააკეთოს სქრინშოთი. დახუროს სესია დასრულების შემდეგ.

## სიმულატორისა და სენდბოქსის ცხოვრების ციკლი {#lifecycle}

ადაპტერის ნაგულისხმები პარამეტრებია Xcode 26.6, iOS 26.5 და iPhone 17 Pro. მათ შესაცვლელად, გადაეცით `xcode`, `runtime` და `device` პარამეტრები `tuistSimulators()`-ში, თავსებადი Xcode-ის ვერსიით, CoreSimulator-ის runtime-ითა და მოწყობილობის ტიპის იდენტიფიკატორებით.

თითოეული worker ან MCP სესია გამოყოფს ანგარიშგებად Mac სენდბოქსს და უკავშირდება ავთენტიფიცირებული გვირაბის მეშვეობით. ადაპტერი შლის სენდბოქსს დასრულებისას. თუ კლიენტი გასვლას დაასრულებს დასუფთავებამდე, სენდბოქსს ექნება 30-წუთიანი მუშაობის ლიმიტი. ადაპტერი მხოლოდ iOS სიმულატორებს უჭერს მხარს.
