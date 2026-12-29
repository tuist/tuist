---
{
  "title": "云端模拟器",
  "titleTemplate": ":title · 功能 · 指南 · Tuist",
  "description": "在 Tuist 的机器上启动 iOS 模拟器和 Android 模拟器，通过控制台、CLI、API 或 MCP 代理驱动它们，并在其上安装你的 Previews。"
}
---
# 云端模拟器 {#cloud-simulators}

云端模拟器是运行在 Tuist 机器上而非你本地机器上的 iOS 模拟器或 Android 模拟器。你请求一台设备，Tuist 会启动它，然后你或编码代理可以从任何地方驱动它：点击、输入和滑动，读取其辅助功能树，截取屏幕截图，录制屏幕，读取应用日志，或在浏览器中实时观看。

你无需创建或管理其运行的机器。Tuist 会将你账户中最多四个 iOS 模拟器放在一台 Mac 上，为每个 Android 模拟器分配一台专属的 Linux 机器，并在你使用完毕后删除它们。每个模拟器按分钟计费。

云端模拟器可以将你的应用作为 <.localized_link href="/guides/features/previews">Preview</.localized_link> 运行，或者运行你自己构建的应用。你可以使用它们在没有 Mac 的情况下尝试拉取请求的构建，让代理检查其自身的更改，或者向队友展示 bug。

## 创建模拟器 {#create}

账户的任何成员都可以创建模拟器。查看者可以查看它们，但不能创建或使用。

| | iOS 模拟器 | Android 模拟器 |
| --- | --- | --- |
| 运行环境 | 一台 Mac，每台最多 4 个 | 专属 Linux 机器 |
| 设备 | iPhone 和 iPad | `pixel_7` |
| 默认设备 | `iPhone 18 Pro` | `pixel_7` |
| 操作系统 | iOS 27.3（默认）、27.2、27.0 | Android 14（API 34） |
| 就绪时间 | 最多约一分钟 | 约 25 秒 |

Tuist 会提前启动少量默认设备（`iPhone 18 Pro` 和 `pixel_7`），因此创建操作通常会直接使用其中之一，并在约一秒内响应。在你账户已运行的 Mac 上创建新的 iOS 模拟器只需几秒钟。当主机繁忙时，创建可能需要几分钟。

### 通过控制台 {#create-dashboard}

打开 **模拟器** 在你的账户侧边栏中，点击 **创建模拟器**. 选择平台、设备，对于 iOS 还需选择运行时，然后点击 **创建**. 模拟器页面会打开，并在设备启动后立即显示。

要运行 Preview，请打开它并点击 **运行**, 然后 **在浏览器中**. Tuist 会使用你创建的最新且仍在运行的该平台模拟器，或者创建一个新模拟器，然后在其中安装并启动 Preview。

### 通过 CLI {#create-cli}

`tuist simulator` 命令需要 Tuist 4.221 或更高版本。登录后，创建一个模拟器：

```bash
tuist auth login
tuist simulator create --account <account-handle>
```

该命令会在模拟器就绪后打印其 ID。传递 `--platform android` 以创建 Android 模拟器，传递 `--device` 以指定其他设备，例如 `--device "iPad Air 11-inch (M4)"`，以及传递 `--runtime "iOS 27.2"` 以指定其他 iOS 运行时。`--preview <id-or-link>` 会在模拟器启动后安装并启动 Preview，`--open` 会在你的 Mac 上的窗口中显示它。

其他所有命令都将模拟器 ID 作为第一个参数。设置 `TUIST_SIMULATOR_ID` 即可省略该参数：

```bash
export TUIST_SIMULATOR_ID=<simulator-id>
tuist simulator list
tuist simulator delete
```

### 通过 API {#create-api}

使用具有沙盒写入权限的账户令牌，通过 `POST /api/accounts/{account_handle}/sandboxes/simulators` 创建模拟器。请求体需要 `platform` (`ios` 或 `android`), `device`, `runtime`（仅限 iOS）和 `wait_seconds`。其他模拟器端点位于 `/api/accounts/{account_handle}/sandboxes/simulators/{simulator_id}` 下； [API 参考](https://tuist.dev/api/docs) 将其列在 **沙盒模拟器**.

如果不指定 `wait_seconds`，请求会一直等待直到模拟器就绪，在主机繁忙时这可能需要几分钟。如果指定了该参数，届时未就绪的模拟器将返回 `creating` 状态并继续启动。使用 `GET .../sandboxes/simulators` 轮询模拟器列表，直到状态变为 `ready`，或者变为带有 `error_code` 和 `error_message` 的 `failed`.

### 通过 MCP 从代理创建 {#create-mcp}

连接到 <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP 服务器</.localized_link> 的代理通过 `create_simulator` 创建模拟器，并获取其 `sandbox_id`, `session` 和 `device_id`。它们使用沙盒设备工具来驱动模拟器，例如 `send_sandbox_device_input`, `get_sandbox_device_ui` 和 `get_sandbox_screenshot`，并传入这三个值。`list_simulators` 和 `delete_simulator` 分别用于列出和删除模拟器。

## 安装你的应用 {#install}

模拟器从以下两个来源之一运行应用：

- **预览** 来自你有权读取的账户项目之一。iOS 模拟器安装使用 `-sdk iphonesimulator` 构建的模拟器版本，Android 模拟器则安装其 APK。请参阅<.localized_link href="/guides/features/previews">预览</.localized_link>以共享预览。
- **你机器上的应用**: 即模拟器 `.app`（或包含它的 `.zip`）或 `.apk`。CLI 会上传它，因此 Tuist 永远不会读取你机器上的路径。

安装方法：

- **控制台**: 点击 **启动预览** 在模拟器页面上，然后选择项目和预览。
- **CLI**: `tuist simulator install --preview <id-or-link> --launch`，或 `tuist simulator install MyApp.app --launch`.
- **API**: 使用 `preview_id` 调用 `POST .../simulators/{simulator_id}/install`，或者使用你将压缩应用上传至 `POST .../simulators/{simulator_id}/uploads` 后获得的 `upload_id`。设置 `launch: true` 即可启动。
- **MCP**: 使用 `preview_id` 和 `launch: true` 调用 `install_simulator_app`.

安装后会返回应用的 bundle identifier，`tuist simulator launch --app-id` 和 `launch_sandbox_app` 工具会使用该标识符再次启动应用。

## 驱动模拟器 {#drive}

CLI、API 和 MCP 提供相同的操作。输入可以通过辅助功能标识符或标签查找元素，因此代理无需从截图中计算坐标，并且可以等待屏幕停止变化后再回答其内容。

| 任务 | CLI (`tuist simulator …`) |
| --- | --- |
| 将屏幕读取为辅助功能树 | `describe-ui`，或 `describe-ui --short` 仅显示可操作的内容 |
| 点击元素或坐标点 | `tap --label "Sign in"`, `tap --id login-button`, `tap --x 120 --y 400` |
| 替换文本框中的文本 | `fill "jane@example.com" --label Email` |
| 在焦点字段中输入 | `type "hello"` |
| 滑动、捏合或旋转 | `swipe --x 200 --y 600 --end-x 200 --end-y 200`, `pinch --scale 2`, `rotate left` |
| 按键或按下硬件按钮 | `key 40` (Return)、`button home` |
| 打开网页或深度链接 | `open-url myapp://settings` |
| 截图 | `screenshot -o screen.png` |
| 录屏 | `record start`，然后 `record stop -o demo.mp4`；录制会在 5 分钟后自动停止 |
| 读取应用日志和崩溃报告 | `logs --app-id com.example.app`, `crashes` |
| 设置位置、发送推送通知 | `location --latitude 52.52 --longitude 13.405`, `push --app-id com.example.app --title Hi` |
| 更改外观、状态栏、剪贴板和权限 | `settings --appearance dark`, `status-bar --time 9:41`, `clipboard --set text`, `privacy --grant photos --app-id com.example.app` |
| 列出已安装的应用 | `apps` |

在任何输入中添加 `--then-describe-ui`，以等待屏幕稳定并打印其内容，而不是休眠并调用 `describe-ui`。运行 `tuist simulator --help` 查看所有命令和选项。<.localized_link href="/guides/features/agentic-coding/mcp#sandboxes">MCP 工具列表</.localized_link>中包含对应的工具。

## 实时观看模拟器 {#view}

每个模拟器在仪表板上都有一个页面，位于 **模拟器** 账户侧边栏中。它会在浏览器中流式传输设备画面，你可以使用鼠标和键盘进行操作。在设备旁边， **活动** 时间线会显示智能体和人员对设备执行了哪些操作、执行者以及执行时间。该页面还提供 **启动预览**, 应用的实时 **日志**, 全屏查看，以及 **删除模拟器**.

- **CLI**: `tuist simulator open` 会在 Mac 上的一个窗口中显示模拟器。点击即为触摸，按住 Option 键可添加第二根手指，Cmd+V 则粘贴 Mac 的剪贴板内容。
- **API 和 MCP**: `POST .../simulators/{simulator_id}/view` 和 `open_simulator_view` 会返回一个 WebSocket URL 用于为你的程序流式传输屏幕画面，以及 `dashboard_url` 即模拟器的页面。智能体可以将该链接传递给已登录 Tuist 的用户。

观看模拟器即视为使用，因此在有人观看时不会被删除。观看会话会在最后一名观众离开 5 分钟后停止。

## 模拟器的生命周期 {#lifetime}

- **模拟器在无使用 10 分钟后会被删除。** 对其进行任何操作、安装或查看，均会计入使用量。使用完毕后请自行删除，以免继续计费。
- **iOS 模拟器的 Mac 最多存活一天。** 当这一天结束时，该 Mac 及其上的所有模拟器都会被删除，即使正在使用中。当 Mac 上的最后一个模拟器被删除时，该 Mac 也会被删除，你的下一个 iOS 模拟器会分配一台新的 Mac。
- **Android 模拟器在启动 6 小时后停止。** 预热状态的模拟器在你获取前可能已启动长达一小时，因此请至少预留 5 小时的使用时间。之后请创建一个新的模拟器。
- **创建失败的模拟器会保留 5 分钟** 并记录其 `error_code` 和 `error_message`，随后被删除。启动超过 5 分钟的模拟器将被视为失败。

模拟器的应用及其数据仅存在于该模拟器上。一旦删除，所有内容都不会保留。

## 限制 {#limits}

- **免费账户最多可同时运行 4 个 iOS 模拟器，Pro 或 Enterprise 账户最多可同时运行 8 个。** 模拟器从创建到删除期间均计入限额，包括启动过程。超出限额的创建请求会立即失败，返回 HTTP 状态码 429 和错误代码 `simulator_limit`。重试无济于事：请删除不再需要的模拟器，或等待未使用的模拟器被删除后，再重新创建。如需提高限额，请升级账户或发送邮件至 contact@tuist.dev。
- **iOS 模拟器有自己独立的限额。** 它们使用的 Mac 不计入你账户的 macOS 沙盒限额。每个 Android 模拟器都在独立的 Linux 机器上运行，这会占用你账户的 Linux 沙盒限额，因此达到限额时，创建 Android 模拟器会返回 `account_limit` 或 `member_limit` 错误。请参阅<.localized_link href="/guides/features/sandboxes#member-limit">沙盒限额</.localized_link>.
- **Tuist 的模拟器主机由所有账户共享。** 当没有足够的资源来创建所需的 Mac 或 Linux 机器时，请求会失败，返回 HTTP 状态码 503 和错误代码 `fleet_busy`。请勿循环重试：请等待几分钟后再次尝试。如果 iOS 模拟器可以运行在你账户现有的 Mac 上（即使是正在启动的 Mac），则不需要分配新的 Mac，因此不会因此被拒绝。
- **<.localized_link href="/guides/features/sandboxes#creator-only">将沙盒访问权限限制为其创建者</.localized_link>也适用于模拟器。** 开启此功能后，只有创建模拟器的用户才能使用、安装或查看该模拟器。

## Android 模拟器目前不支持的功能 {#android}

Android 模拟器使用与 iOS 模拟器相同的命令、端点和工具，但存在以下限制：

- **仅支持一种设备和一个 Android 版本**: Android 14（API 34）上的 `pixel_7`。不支持 `--runtime`，也不支持其他硬件配置文件。
- **不支持旋转、摇晃或捏合手势。** 实时视图提供返回、主页和应用切换器，而不是旋转和摇晃。
- **不支持 `fill`.** 点击文本框，然后输入。
- **无崩溃列表。** 应用的崩溃信息会显示在其日志（`tuist simulator logs`）中，即该应用的模拟器 logcat。
- **不支持位置、推送通知、外观、状态栏、剪贴板或隐私设置。**
- **软件渲染。** 模拟器在没有 GPU 的情况下进行渲染，因此动画和游戏的运行速度比在真机或本地模拟器上慢。
- **坐标以像素为单位**, 而非 iOS 中的点。

## 计费 {#pricing}

每个 iOS 模拟器或 Android 模拟器需支付 **每分钟 $0.02**, 从启动到删除期间。其运行的 Mac 或 Linux 机器不计费。iOS 模拟器每分钟消耗你账户免费 macOS 分钟的 0.4 倍，因此 100 分钟免费 macOS 额度可覆盖 250 分钟模拟器时间，而模拟器每分钟按实际价值消耗免费 Linux 额度。你账户的“使用情况”页面会在单独的卡片中显示模拟器。请参阅<.localized_link href="/guides/features/sandboxes#pricing">沙盒计费</.localized_link>了解免费额度和套餐详情。

免费套餐的账户在免费额度用完后，直到下个月之前都无法创建模拟器；此时会收到 `allowance_exhausted` 错误。
