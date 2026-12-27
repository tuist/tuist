---
{
  "title": "Struo 预览",
  "titleTemplate": ":title · 预览 · Tuist",
  "description": "通过 Struo 的原生 Tuist 提供程序发布 Android、Apple 模拟器及 macOS 应用预览。"
}
---
# Struo 预览 {#struo-previews}

<a id="once-previews"></a>

[Struo](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-previews#publish-application-previews) 可将应用构建产物发布到 Tuist，让团队成员无需在本地重新构建即可试用。请使用 [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) 或更高版本，以及支持产物接收器的 Tuist 服务器。

## 配置目标

完成<.localized_link href="/guides/get-started/struo-project">Struo 入门</.localized_link>，然后在工作区的 `struo.star` 中添加工件绑定。如果 provider 已配置缓存，请复用该 provider，并将 `artifacts` 添加到现有的 `use_infrastructure` 调用中，因为 Struo 只接受一个：

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo auth login --provider tuist
struo artifact publish MyApplication --track review
```

接收器会保留完整的集合、成员清单和有效载荷，包括未知接口。受支持的原生接口会使用项目的默认可见性、访问权限和分发设置异步投影到预览中。通用产物内容保持私有，即使在公开项目中也是如此。回执确认的是产物已存储，而非预览处理已完成；其 URL 会打开项目的预览列表。

## 符合条件的应用

Apple 投影接受在 macOS 上导出的临时签名 macOS 和模拟器应用的 `dev.struo.apple-install.v2` 元数据。物理设备应用不符合条件。Android 投影接受带有已验证签名的 `dev.struo.android-install.v1` 元数据。Struo 仅批准对调试签名且非插桩的 APK 进行自动发布。未知接口仍可作为产物下载，但不会创建预览。Android 安装链接会保留 `.apk` 文件名，即使有效载荷是存储在内容摘要下的。

## 在构建后选择加入发布

在同一个 `use_infrastructure` 调用中列出应用：

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
    publish_on_build = ["MyApplication"],
)
```

```bash
struo artifact publish MyApplication --allow-on-build
struo build MyApplication
```

所有请求的构建都必须成功。自动发布还需要生产者对整个闭包的批准，以及对本机、工作区、确切端点、目标和稳定的 Tuist 项目目标的本地授权。如果没有策略或授权，就不会有产物发布的网络请求。普通的 Struo 构建不会受到隐式发布副作用的影响。

重放相同的已保留发布会验证远程回执并避免再次上传。这与 `tuist share` 的重复构建行为不同。.

## 保留期限

在托管的 Tuist 上，产物发布会在 30 天后过期。自托管实例使用 `TUIST_APP_PREVIEW_RETENTION_DAYS`；如果不设置，则会禁用此系列的过期机制。过期记录会作为墓碑保留，无法通过重放相同意图来重新激活。现有的 `tuist share` 签名、可见性和分发工作流保持不变。

请参阅 <.localized_link href="/guides/features/previews#run-a-preview">运行预览</.localized_link> 以了解如何运行已发布的构建、访问权限、轨道以及 README 徽章。

## Apple 预览

对于符合条件的 Apple 模拟器和 macOS 预览，请参阅 <.localized_link href="/guides/features/previews/run/macos">Tuist macOS 伴侣应用说明</.localized_link>。物理设备应用仍不符合 Struo 发布条件。
