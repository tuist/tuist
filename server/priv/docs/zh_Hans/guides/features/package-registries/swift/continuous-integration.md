---
{
  "title": "持续集成",
  "titleTemplate": ":title · Swift · Package Registries · Features · Guides · Tuist",
  "description": "了解如何在持续集成中使用 Tuist Registry。"
}
---
# 持续集成 (CI) {#continuous-integration-ci}

该 Registry 在 CI 上开箱即用，无需任何额外的身份验证设置。默认情况下，未经身份验证的请求速率限制为 **每分钟 1,000 个请求** 每个 IP 地址。

如果你需要更高的速率限制，即 **每分钟 20,000 个请求**, 你可以通过运行 `tuist registry login` 进行身份验证。这需要设置 `TUIST_TOKEN` 环境变量。你可以按照<.localized_link href="/guides/server/authentication#account-tokens">身份验证指南</.localized_link>创建账户令牌。.

> [!NOTE]
> 仅当你使用 `tuist registry login` 获取更高的速率限制时，才需要以下钥匙串设置。在大多数情况下，默认的未身份验证速率限制已足够，你可以完全跳过此步骤。
>
> 此外，仅在使用包的 Xcode 集成时，才需要创建新的预解锁钥匙串。


由于 `tuist registry login` 将凭据存储在钥匙串中，你需要确保在 CI 环境中可以访问该钥匙串。请注意，某些 CI 提供商或自动化工具（如 [Fastlane](https://fastlane.tools/) ）已经会创建临时钥匙串或提供内置的创建方法。不过，你也可以通过创建包含以下代码的自定义步骤来创建：
```bash
TMP_DIRECTORY=$(mktemp -d)
KEYCHAIN_PATH=$TMP_DIRECTORY/keychain.keychain
KEYCHAIN_PASSWORD=$(uuidgen)
security create-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
security set-keychain-settings -lut 21600 $KEYCHAIN_PATH
security default-keychain -s $KEYCHAIN_PATH
security unlock-keychain -p $KEYCHAIN_PASSWORD $KEYCHAIN_PATH
```

确保你的默认钥匙串已创建并解锁 _，在_ 运行 `tuist registry login`.

## 跨环境增量解析 {#incremental-resolution-across-environments}

使用我们的 Registry 进行全新/冷启动解析会稍快一些，如果你在 CI 构建之间持久化已解析的依赖，还能获得更大的提升。请注意，得益于 Registry，你需要存储和恢复的目录大小比不使用 Registry 时小得多，从而显著减少耗时。
在使用默认 Xcode 包集成时缓存依赖，最佳方法是在通过 `xcodebuild` 解析依赖时指定自定义的 `clonedSourcePackagesDirPath`。这可以通过在 `Tuist.swift` 文件中添加以下内容来实现：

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

此外，你还需要找到 `Package.resolved` 的路径。你可以通过运行 `ls **/Package.resolved` 来获取该路径。路径应类似于 `App.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved`.

对于 Swift 包和基于 XcodeProj 的集成，我们可以使用默认的 `.build` 目录，该目录位于项目根目录或 `Tuist` 目录中。在设置流水线时，请确保路径正确。

以下是使用默认 Xcode 包集成时，用于解析和缓存依赖的 GitHub Actions 工作流示例：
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
