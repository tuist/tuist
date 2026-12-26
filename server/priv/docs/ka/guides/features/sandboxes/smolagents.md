---
{
  "title": "smolagents",
  "titleTemplate": ":title · სენდბოქსები · ფუნქციები · გზამკვლევები · Tuist",
  "description": "გაუშვით კოდი, რომელსაც smolagents-ის CodeAgent წერს Tuist Sandboxes-ში, Linux-ზე ან macOS-ზე Xcode-ით, tuist-smolagents პაკეტის გამოყენებით."
}
---
# smolagents {#smolagents}

[smolagents](https://huggingface.co/docs/smolagents) არის Hugging Face-ის აგენტების ბიბლიოთეკა. მისი `CodeAgent` თითოეულ მოქმედებას Python-ის კოდის სახით წერს, ხოლო [კოდის შემსრულებელი](https://huggingface.co/docs/smolagents/tutorials/secure_code_execution) წყვეტს, სად გაეშვება ეს კოდი. პაკეტი `tuist-smolagents` მას Tuist-ის <.localized_link href="/guides/features/sandboxes">სენდბოქსში</.localized_link> უშვებს, Linux-ზე ან Mac-ზე Xcode-ით, რათა `CodeAgent`-მა შეძლოს Apple-ის პლატფორმის კოდის აწყობა და დატესტვა. მოდელი კვლავ თქვენს მანქანაზე მუშაობს; სენდბოქსში მხოლოდ აგენტის კოდი და მისი შედეგები გადაიცემა.

## ინსტალაცია {#install}

```bash
pip install tuist-smolagents
```

პაკეტს სჭირდება Python 3.10 ან უფრო ახალი ვერსია და `smolagents` 1.25.0 ან უფრო ახალი.

## ავთენტიფიკაცია {#authenticate}

შექმენით <.localized_link href="/guides/server/authentication#account-tokens">ანგარიშის ტოკენი</.localized_link> `account:sandboxes:write` სკოპით და დააყენეთ ის თქვენი ანგარიშის handle-ით:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name smolagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

ასევე შეგიძლიათ გადასცეთ ისინი კოდში, როგორც `token` და `account_handle`.

## CodeAgent-ის გაშვება სენდბოქსში {#agent}

გადაეცით აგენტს `TuistExecutor` მისი `executor`-ის სახით. აგენტის კონტექსტის მენეჯერად გამოყენება სენდბოქსს შლის აგენტის დასრულებისას. ეს აგენტი ამოწმებს Swift-ის toolchain-ს Mac-ზე:

```python
from smolagents import CodeAgent, InferenceClientModel
from tuist_smolagents import TuistExecutor

executor = TuistExecutor(platform="darwin", additional_imports=["subprocess"])
with CodeAgent(
    model=InferenceClientModel(),
    tools=[],
    executor=executor,
    additional_authorized_imports=["subprocess"],
) as agent:
    agent.run("Which Swift version is installed? Run `xcrun swift --version`.")
```

სენდბოქსი ინახავს ერთ Python-პროცესს აგენტისთვის, ასე რომ ცვლადები და იმპორტები გადადის ერთი ნაბიჯიდან მეორეზე, ისევე როგორც smolagents-ის სხვა შემსრულებლებში. თითოეული ნაბიჯის ჟურნალი შეიცავს მის მიერ გაშვებული პროცესების შედეგებს, როგორიცაა `xcodebuild` ან `swift test`, ასე რომ აგენტი ხედავს კომპილატორის შეცდომებს. კონტექსტის მენეჯერის გარეშე, გამოიძახეთ `agent.cleanup()` ან `executor.cleanup()` სენდბოქსის წასაშლელად.

`additional_imports` ჩამოთვლის პაკეტებს, რომლებიც უნდა დაინსტალირდეს `pip install`-ით სენდბოქსში. smolagents არ გადასცემს აგენტის `additional_authorized_imports`-ს თქვენს მიერ შექმნილ შემსრულებელს, ამიტომ ჩამოთვალეთ ისინი ორივე ადგილას. სტანდარტული ბიბლიოთეკის მოდულები, როგორიცაა `subprocess`, გამოტოვებულია.

## აირჩიეთ Linux ან macOS {#platforms}

სენდბოქსები ეშვება Linux-ზე, თუ არ დააყენებთ `platform`-ს `darwin`-ზე. `create_kwargs` იღებს სენდბოქსის ნებისმიერ სხვა ველს, როგორიცაა მისი სიცოცხლის ხანგრძლივობა, ზომა ან Xcode:

```python
executor = TuistExecutor(
    platform="darwin",
    create_kwargs={"xcode_version": "26.1.1", "lifetime_seconds": 3600},
)
```

იხილეთ <.localized_link href="/guides/features/sandboxes#xcode">აირჩიეთ Xcode</.localized_link> და <.localized_link href="/guides/features/sandboxes#platforms">Linux და macOS</.localized_link> ხელმისაწვდომი ვერსიებისა და ზომებისთვის. სენდბოქსი ნაგულისხმევად ორი საათით ცოცხლობს; `lifetime_seconds` აყენებს მაქსიმუმ ერთ დღეს.

როცა ყველა ჰოსტი დაკავებულია, შემსრულებელი სენდბოქსს მაქსიმუმ ხუთი წუთის განმავლობაში ითხოვს; `capacity_wait_seconds` ცვლის ამ დროს.

## ლიმიტები {#limits}

როგორც smolagents-ის სხვა დაშორებული შემსრულებლები, `TuistExecutor` არ უჭერს მხარს მართვად აგენტებს. მნიშვნელობები, რომლებსაც აგენტი აბრუნებს, გადაიცემა JSON-ის სახით; დააყენეთ `allow_pickle=True`, ასევე მიიღოს მნიშვნელობები, რომლებიც მხოლოდ pickle-ს შეუძლია გადატანა, და მხოლოდ მაშინ, როცა ენდობით სენდბოქსში არსებულ კოდს, რადგან unpickling-ს შეუძლია ნებისმიერი კოდის შესრულება.
