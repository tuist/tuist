---
{
  "title": "Использование Tuist со Swift Package",
  "titleTemplate": ":title · Внедрение · Проекты · Возможности · Руководства · Tuist",
  "description": "Узнайте, как использовать Tuist со Swift Package."
}
---
# Использование Tuist со Swift Package <Badge type="warning" text="beta" /> {#using-tuist-with-a-swift-package-badge-typewarning-textbeta-}

Tuist поддерживает использование `Package.swift` в качестве DSL для ваших проектов и преобразует цели пакета в нативный проект и цели Xcode.

> [!WARNING]
> Цель этой возможности — предоставить разработчикам простой способ оценить влияние внедрения Tuist в их Swift-пакеты. Поэтому мы не планируем поддерживать весь спектр функций Swift Package Manager и переносить все уникальные возможности Tuist, такие как <.localized_link href="/guides/features/projects/code-sharing">хелперы описания проекта</.localized_link> в мир пакетов.


> [!NOTE]
> **Корневая директория**
>
> Команды Tuist ожидают определенную <.localized_link href="/guides/features/projects/directory-structure#standard-tuist-projects">структуру каталогов</.localized_link>, корень которой определяется наличием каталога `Tuist` или `.git`.


## Использование Tuist со Swift Package {#using-tuist-with-a-swift-package}

Мы воспользуемся Tuist вместе с [TootSDK Package](https://github.com/TootSDK/TootSDK) репозиторием, который содержит Swift-пакет. Первое, что нам нужно сделать, — это клонировать репозиторий:

```bash
git clone https://github.com/TootSDK/TootSDK
cd TootSDK
```

Перейдя в директорию репозитория, нам нужно установить зависимости Swift Package Manager:

```bash
tuist install
```

Под капотом `tuist install` использует Swift Package Manager для разрешения и загрузки зависимостей пакета.
После завершения разрешения зависимостей вы можете сгенерировать проект:

```bash
tuist generate
```

Готово! У вас есть нативный проект Xcode, который можно открыть и начать работу.
