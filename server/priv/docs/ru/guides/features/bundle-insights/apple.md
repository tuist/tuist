---
{
  "title": "Apple",
  "titleTemplate": ":title · Аналитика бандлов · Возможности · Руководства · Tuist",
  "description": "Анализируйте бандлы iOS, iPadOS, macOS, watchOS и tvOS (.ipa, .xcarchive, .app) с помощью Tuist Bundle Insights."
}
---
# Apple {#bundle-insights-apple}

Проанализируйте бандл Apple, указав `tuist inspect bundle` архив, установочный файл или собранное приложение:

::: code-group
```bash [Analyze an .ipa]
tuist inspect bundle App.ipa
```
```bash [Analyze an .xcarchive]
tuist inspect bundle App.xcarchive
```
```bash [Analyze an app bundle]
tuist inspect bundle App.app
```
```bash [Analyze by app name]
tuist inspect bundle App --platforms ios --configuration Debug
```
<!-- -->
:::

Если вместо пути в macOS вы указываете имя приложения, Tuist находит собранное `.app` в продуктах сборки Xcode (учитывая `--derived-data-path` если он задан), так же, как это делает `tuist share` сам Xcode.

<!-- @snippet: ./_upload-result -->

## Сравнение с App Store Connect {#app-store-connect}

Tuist измеряет бандл точно так, как вы его предоставляете, и не применяет [адаптацию приложения](https://developer.apple.com/documentation/xcode/reducing-your-app-s-size). Указанные размеры соответствуют **универсальной** (неадаптированной) версии — строке «Universal» в отчете о размерах файлов приложения в App Store Connect, а не вариантам для конкретных устройств.

Ожидайте, что значения будут находиться в том же диапазоне, что и в строке Universal, но не будут идентичны:

- **Размер при установке** близок к универсальному размеру при установке. App Store Connect сообщает немного большее значение, поскольку включает накладные расходы на устройстве, такие как выделение блоков файловой системы и собственные оценки Apple, которые не учитываются при простом измерении размера файла.
- **Размер при скачивании** меньше универсального размера при скачивании. Apple шифрует бинарный файл приложения после загрузки, а зашифрованные данные сжимаются менее эффективно, поэтому сжатый файл для скачивания в App Store оказывается больше, чем `.ipa` архив, который измеряет Tuist. Это происходит на стороне Apple после загрузки, поэтому не отражается в значениях Tuist.

Строки для конкретных устройств в App Store Connect еще меньше, поскольку адаптация приложения удаляет архитектуры процессора и варианты ресурсов, которые не нужны конкретному устройству. В настоящее время Tuist не сообщает адаптированные размеры для конкретных устройств.

<!-- @snippet: ./_shared -->

