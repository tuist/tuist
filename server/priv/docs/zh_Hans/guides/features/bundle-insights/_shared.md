## 标签 {#tags}

上传 Bundle 时附加标签，以区分构建变体、环境或发布渠道。Bundle 标签遵循与 Build Insights 标签相同的约定：

```bash
tuist inspect bundle App.ipa --tags paid production
```

在 CI 中，你还可以使用 `TUIST_BUNDLE_TAGS`:

```bash
TUIST_BUNDLE_TAGS="paid,production" tuist inspect bundle App.ipa
```

显式 `--tags` 指定的标签会替换环境变量中的标签。标签可包含字母、数字、连字符和下划线，每个 Bundle 最多 10 个标签，每个标签最多 50 个字符。Android Bundle 也适用相同的选项。 `--json` 仍仅限本地使用，不会上传标签或 Bundle。

标签显示在 Bundle 名称旁边和 Bundle 详情中。使用仪表板的 **标签** 筛选器并输入标签，以在 Bundle 列表中包含或排除它。匹配是精确且区分大小写的，即使筛选操作符标记为 **包含** 和 **不包含**: `paid` 不匹配 `paid-extra`。要从 CLI 进行筛选：

```bash
tuist bundle list --tags paid production
```

CLI、API（`?tags=paid,production`）和 MCP `list_bundles` 工具（`tags: ["paid", "production"]`）返回包含 **所有** 指定标签的 Bundle。API 上传接受 `bundle.custom_metadata.tags`；列表和详情响应返回 `custom_metadata.tags`。现有的无标签 Bundle 仍像以前一样可用。标签用于筛选 Bundle 列表；它们不会更改大小图表或自动比较和阈值基线。

现有客户端可以继续上传和读取无标签的 Bundle。更新后的客户端还可以读取省略 `custom_metadata`的旧版服务器的响应。存储和筛选标签需要支持 Bundle 标签的服务器版本：旧版服务器会忽略上传元数据并拒绝标签筛选。当未提供标签时，更新后的客户端会同时省略上传元数据和标签查询参数。

## 了解 Bundle 大小 {#understanding-sizes}

对于每个分析的 Bundle，Tuist 会报告两个值：

- **安装大小**: 应用安装在设备上后占用的空间。
- **下载大小**: 用户下载的压缩大小。对于 Apple Bundle，此值仅针对 `.ipa` （归档大小）报告；对于 `.xcarchive` 或 `.app` 输入，则不可用。

大小以字节为单位存储，并使用十进制约定显示，其中 1 MB 为 1,000,000 字节，1 GB 为 1,000,000,000 字节，这与 Apple 用于报告存储和应用大小的约定相同（请参阅 [Apple 设备上存储容量的计算方式](https://support.apple.com/en-us/102119)）。733,446,863 字节的安装大小显示为 733.4 MB。

## 持续集成 {#continuous-integration}

要跟踪 Bundle 大小随时间的变化，请在 CI 上分析 Bundle。首先，确保你的 CI 已 <.localized_link href="/guides/server/authentication#continuous-integration">通过身份验证</.localized_link>.

Tuist 还需要知道将 Bundle 报告给哪个项目。如果尚未连接项目，请运行 `tuist init`，或自行声明 handle：

::: code-group
```swift [Tuist.swift]
let tuist = Tuist(fullHandle: "my-account/my-project")
```
```toml [tuist.toml]
project = "my-account/my-project"
```
<!-- -->
:::

使用 <.localized_link href="/references/tuist-toml">`tuist.toml`</.localized_link> 用于没有 Swift manifest 的项目，例如 Gradle 项目。当两个文件同时存在时， `Tuist.swift` 将优先生效。

GitHub Actions 工作流示例：

::: code-group
```yaml [Apple]
name: Build

jobs:
  build:
    steps:
      - # Build your app
      - name: Analyze bundle
        run: tuist inspect bundle App.ipa
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```
```yaml [Android]
name: Build

jobs:
  build:
    steps:
      - # Build your app
      - name: Analyze bundle
        # .aab is recommended over .apk for more accurate size analysis
        run: tuist inspect bundle App.aab
        env:
          TUIST_TOKEN: ${{ secrets.TUIST_TOKEN }}
```
<!-- -->
:::

设置完成后，你可以查看包体大小随时间的变化趋势：

![包体大小趋势图](/images/guides/features/bundle-size/bundle-size-graph.png)

## 拉取/合并请求评论 {#pullmerge-request-comments}

> [!WARNING]
> **需要集成 Git 代码托管平台**
>
> 若要获取自动的拉取/合并请求评论，请将你的 <.localized_link href="/guides/server/accounts-and-projects">Tuist 项目</.localized_link> 与 Git 代码托管平台集成： <.localized_link href="/guides/integrations/gitforge/github">GitHub</.localized_link>, <.localized_link href="/guides/integrations/gitforge/origin">Cursor Origin</.localized_link>，或 <.localized_link href="/guides/integrations/gitforge/entire">整个</.localized_link>.

当你的 Tuist 项目连接到 Git 平台（如 [GitHub](https://github.com)）后，每次运行 `tuist inspect bundle`:

![包含已检查包体的 GitHub App 评论](/images/guides/features/bundle-size/github-app-with-bundles.png)

## 大小阈值 {#size-thresholds}

> [!WARNING]
> **需要集成 Git 代码托管平台**
>
> 要使用大小阈值，请将 [Tuist GitHub App](https://github.com/apps/tuist) 连接到你的项目。你可以在项目的集成页面进行此操作。

大小阈值允许你在包体大小相比基线分支增加超过设定的百分比或绝对大小时，阻止拉取请求。当违反阈值时，Tuist 会在 PR 提交上创建一个 GitHub Check Run，阻止合并，直到大小增加问题解决：

![显示包体大小阈值超限的 PR 状态检查](/images/guides/features/bundle-size/github-pr-check-status.png)

该 Check Run 会显示基线大小、当前大小以及以配置单位表示的变化量。如果增加是符合预期的，你可以直接在 GitHub UI 中点击 **接受** 按钮：

![显示阈值违反的 GitHub Check Run](/images/guides/features/bundle-size/github-check-run-threshold.png)

### 配置 {#size-thresholds-configuration}

要配置阈值，请前往项目的 **设置 > Bundles** 标签页：

![包体大小阈值设置](/images/guides/features/bundle-size/bundle-size-thresholds.png)

选择 **安装大小** 或 **下载大小**, 然后选择 **阈值类型**:

- **百分比 (%)**: 限制相对于基线大小的增长。支持诸如 `0.47` 这样的小数百分比。现有的百分比阈值保留其配置的值和行为。
- **绝对大小 (MB)**: 通过固定数值限制增长，独立于基线大小。输入 `1.5` 以允许最多 1.5 MB 的增长。MB 使用十进制单位：1 MB = 1,000,000 字节。值必须解析为正整数字节数。

![绝对 Bundle 大小增长阈值配置](/images/guides/features/bundle-size/absolute-size-threshold.png)

两种类型都会与所配置的 **基线分支** 上具有相同名称、相同 Bundle 类型（例如 `.app` 或 `.ipa`），并且至少有一个共同平台，因此模拟器 `.app` 仅与模拟器 `.app` 上传进行比较。可选的 **Bundle 名称** 将规则限制为该 Bundle。仅当增长 **超过** 限制时检查才会失败；增长相等、大小不变或减少均视为通过。如果没有匹配的基线或所选指标的记录大小，则跳过该规则。绝对限制支持零大小基线；百分比限制会继续跳过它，因为百分比增长未定义。

### 限制可接受增长的人员 {#size-thresholds-approvals}

默认情况下，任何对仓库具有写入权限的人都可以接受大小增加，因为 GitHub 只会向这些人显示该按钮。要缩小范围，请在 **谁可以接受** 下的 **设置 > Bundles**:

- **任何人**: ，这是默认设置。任何对仓库具有写入权限的人。
- **选定的 GitHub 用户**: ，仅限你添加的 GitHub 用户名。

不在列表中的人员会导致检查失败并附带说明，同时按钮仍保留给有权使用它的人。
