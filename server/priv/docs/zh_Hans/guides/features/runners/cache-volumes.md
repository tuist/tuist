---
{
  "title": "缓存卷",
  "titleTemplate": ":title · 运行器 · 功能 · 指南 · Tuist",
  "description": "在 GitHub Actions、Buildkite 和 GitLab CI 的 Tuist Linux 或 macOS 运行器作业之间，保留 Xcode、模块和 Gradle 缓存以及任何其他目录。"
}
---
# 缓存卷 {#cache-volumes}

Tuist 运行器可在作业间保留缓存，使全新运行器无需冷启动。
每个作业都会获得最新保存内容的私有可写副本。

- **托管缓存** 用于保留 Xcode 编译缓存、Tuist 的模块缓存以及
  Gradle 缓存，每种只需一个步骤。Tuist 知道每个缓存的存放位置，并
  将其保存在自己的存储中。
- **自定义卷** 用于保留任何其他目录，例如包管理器的
  下载缓存，并使用你选择的键进行标识。

将这些步骤添加在 checkout 之后、使用缓存的命令之前。在
非 Tuist 运行器上，它们不会执行任何操作，且缓存问题永远不会
导致作业失败：该步骤会记录一条警告，作业将继续使用空的
缓存。

> [!NOTE]
> macOS 27 上的运行器目前尚不支持附加缓存卷或缓存的检出。它们的
> 缓存步骤会记录一条警告，作业将继续以空缓存运行，并且
> `actions/checkout` 会像往常一样克隆仓库。

## 托管缓存 {#managed-caches}

这些步骤仅决定缓存的存放位置。请保留你现有的缓存设置：
`tuist setup cache`，或开启编译缓存的构建设置（请参阅
<.localized_link href="/guides/features/cache/xcode-cache">Xcode 缓存指南</.localized_link>),
模块缓存的身份验证，以及
<.localized_link href="/guides/features/cache/gradle-cache">Tuist Gradle 插件</.localized_link>（用于 Gradle 的远程构建缓存）。
在 GitLab CI 中，使用 `!reference` 组合代码片段，因为 `extends` 会替换
`before_script`.

### Xcode 缓存 {#xcode-cache}

在 macOS 运行器上保留 Xcode 编译缓存的存储。

::: code-group

```yaml [GitHub Actions]
jobs:
  build:
    runs-on: tuist-macos
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/xcode-cache@v1
      - run: xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```

```yaml [Buildkite]
steps:
  - label: Build
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/xcode-cache-gitlab/v1/xcode-cache.yml

build:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-xcode-cache, before_script]
  script:
    - xcodebuild build -scheme App -destination 'generic/platform=iOS Simulator' COMPILATION_CACHE_ENABLE_CACHING=YES
```
<!-- -->
:::

#### 通过远程缓存共享 {#xcode-remote-cache}

缓存卷会将编译输出保留在 Runner 上，因此只有恢复了
热卷的任务才能重用这些输出。若要在不同 Runner 之间以及与开发者
机器之间共享，还需开启 Tuist 的
<.localized_link href="/guides/features/cache/xcode-cache">远程 Xcode 缓存</.localized_link>:
在 `Tuist.swift` 中设置 `enableCaching`，并在运行 `tuist setup cache` 之前
构建。`tuist generate` 会添加缓存设置；对于 Tuist 不
生成的项目，请手动添加 `tuist setup cache` 打印出的设置。

::: code-group

```yaml [GitHub Actions]
jobs:
  build:
    runs-on: tuist-macos
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/xcode-cache@v1
      - uses: jdx/mise-action@v4
      - run: tuist auth login
      - run: tuist setup cache
      - run: tuist generate --no-open
      - run: tuist test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-macos
    plugins:
      - tuist/xcode-cache#v1: ~
    command: |
      mise install
      tuist auth login
      tuist setup cache
      tuist generate --no-open
      tuist test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/xcode-cache-gitlab/v1/xcode-cache.yml

test:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-xcode-cache, before_script]
  script:
    - mise install
    - tuist auth login
    - tuist setup cache
    - tuist generate --no-open
    - tuist test
```
<!-- -->
:::

存储数据会保留在卷上：恢复了热卷的任务会在
本地重用，而从空卷开始的任务则会从
远程缓存获取输出。在保存卷之前，Runner 最多会等待两分钟，
以确保任务的上传内容到达远程缓存，因此保存的存储绝不会包含
远程缓存中不存在的输出。如果上传未能及时完成，
任务对卷的更改将被丢弃。若需仅从 CI 上传，请参阅
<.localized_link href="/guides/features/cache/xcode-cache#cache-upload-policy">缓存上传策略</.localized_link>.

### 模块缓存 {#module-cache}

在 macOS 运行器上保留 Tuist 的本地缓存：
<.localized_link href="/guides/features/cache/module-cache">模块缓存</.localized_link>二进制文件、编译后的清单、插件和选择性测试结果。

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-macos
    permissions:
      contents: read
      id-token: write
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/module-cache@v1
      - uses: jdx/mise-action@v4
      - run: tuist auth login
      - run: tuist install
      - run: tuist generate --no-open
      - run: tuist test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-macos
    plugins:
      - tuist/module-cache#v1: ~
    command: |
      mise install
      tuist auth login
      tuist install
      tuist generate --no-open
      tuist test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/module-cache-gitlab/v1/module-cache.yml

test:
  tags: [tuist-macos]
  before_script:
    - !reference [.tuist-module-cache, before_script]
  script:
    - mise install
    - tuist auth login
    - tuist install
    - tuist generate --no-open
    - tuist test
```
<!-- -->
:::

### 按应用分离缓存 {#separate-caches-per-app}

同一仓库的作业共享其 Xcode 缓存和模块缓存。当作业
构建不同的应用时，请使用 `key` 为每个应用分配独立的缓存，这样作业会恢复
其应用填充的缓存。每个键都是一个独立的卷，即 `tuist-xcode-<key>` 或
`tuist-module-<key>`，具有独立的容量、保存和保留策略。键的长度最多
为 64 个字符，可包含字母、数字、`.`, `_` 或 `-`；未指定键的作业将继续共享
默认缓存

::: code-group

```yaml [GitHub Actions]
- uses: tuist/xcode-cache@v1
  with:
    key: rider
```

```yaml [Buildkite]
plugins:
  - tuist/xcode-cache#v1:
      key: rider
```

```yaml [GitLab CI]
build-rider:
  variables:
    TUIST_XCODE_CACHE_KEY: rider
```
<!-- -->
:::

模块缓存接受相同的输入（在 GitLab CI 中为 `TUIST_MODULE_CACHE_KEY`）。
不支持密钥的 Runner 镜像会发出警告并使用共享缓存。

### Gradle 缓存 {#gradle-cache}

保留 Gradle 用户主目录下的 `caches` 和 `wrapper` 目录（适用于 Linux 和
macOS 运行器）：依赖项、转换后的 jar、编译后的构建脚本和
Gradle 发行版。如果使用了该步骤，请在执行前设置 `GRADLE_USER_HOME`，
并关闭对这些目录的其他缓存，例如在行上配置 `cache: gradle`
`actions/setup-java`.

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: actions/setup-java@v4
        with:
          distribution: temurin
          java-version: '21'
      - uses: tuist/gradle-cache@v1
      - run: ./gradlew test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-linux
    plugins:
      - tuist/gradle-cache#v1: ~
    command: ./gradlew test
```

```yaml [GitLab CI]
include:
  - remote: https://raw.githubusercontent.com/tuist/gradle-cache-gitlab/v1/gradle-cache.yml

test:
  tags: [tuist-linux]
  before_script:
    - !reference [.tuist-gradle-cache, before_script]
  script:
    - ./gradlew test
```
<!-- -->
:::

Gradle 缓存也接受一个 `key`（在 GitLab CI 中为 `TUIST_GRADLE_CACHE_KEY`），因此
同一仓库内的项目会保留独立的缓存（`tuist-gradle-<key>`）。Gradle
仅在其守护进程停止时才会清理用户主目录，因此该步骤会让任务的
首次构建执行清理，而后续构建则保持不变。

## 自定义卷 {#custom-volumes}

选择一个稳定的 `key` 和 `path`，然后在安装
依赖项之前挂载该卷。路径必须为空或不存在。移除任何向该目录写入的归档缓存或
产物恢复。要在一个卷中保留多个目录，
请参阅
[单个卷中的多个目录](#several-directories-in-one-volume).

::: code-group

```yaml [GitHub Actions]
jobs:
  test:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: npm
          path: ~/.npm
      - run: npm ci
      - run: npm test
```

```yaml [Buildkite]
steps:
  - label: Test
    agents:
      queue: tuist-linux
    plugins:
      - tuist/cache-volume#v1:
          volumes:
            - key: npm
              path: ~/.npm
    command: |
      npm ci
      npm test
```

```yaml [GitLab CI]
test:
  tags: [tuist-linux]
  before_script:
    - tuist-cache-volume --key npm --path ~/.npm
  script:
    - npm ci
    - npm test
```
<!-- -->
:::

### 单个卷中的多个目录 {#several-directories-in-one-volume}

一个卷可以容纳多个目录。在 GitHub Actions 中，每行列出一个
行；在 Buildkite 中，将 `path` 设置为列表；在 GitLab CI 中，每次传递 `--path`
目录。空行及其周围的空白字符将被忽略。

::: code-group

```yaml [GitHub Actions]
jobs:
  lint:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - uses: tuist/cache-volume@v1
        with:
          key: python-tools
          path: |
            ~/.cache/pip
            ~/.cache/pre-commit
      - run: pip install pre-commit
      - run: pre-commit run --all-files
```

```yaml [Buildkite]
steps:
  - label: Lint
    agents:
      queue: tuist-linux
    plugins:
      - tuist/cache-volume#v1:
          volumes:
            - key: python-tools
              path:
                - ~/.cache/pip
                - ~/.cache/pre-commit
    command: |
      pip install pre-commit
      pre-commit run --all-files
```

```yaml [GitLab CI]
lint:
  tags: [tuist-linux]
  before_script:
    - tuist-cache-volume --key python-tools --path ~/.cache/pip --path ~/.cache/pre-commit
  script:
    - pip install pre-commit
    - pre-commit run --all-files
```
<!-- -->
:::

- **共享容量** 所有路径共享该卷的容量，并
  一起恢复和保存。
- **将小型且相关的目录分组。** 为大型或频繁变化的目录
  分配独立的卷。
- **禁止嵌套。** 同一卷中的路径不得相互包含。
- **更改列表会触发冷启动。** 每个路径都存储在卷内的独立目录中，
  通过路径的书写方式来标识。在
  单个路径和多个路径之间切换，或者添加、移除或重写路径，都会改变该
  布局：更改后，受影响路径的第一个任务将从冷启动开始。
  不再列出的路径的内容将保留在卷中，直到你
  删除它为止。

### 密钥的工作方式 {#how-keys-work}

键用于命名一个随时间变化的卷；它不是固定
快照的名称，例如 `actions/cache` 的键。

- **每个键对应一个缓存卷。** 每个键的作用域限定在仓库（在 Buildkite 中，
  是流水线；在 GitLab CI 中，是项目）、平台、CPU 架构和用户。
  每个挂载该卷的作业都会从最新保存的内容开始，符合条件的
  作业会将其更改保存回同一个卷。
- **保持键稳定。** 不要在键中包含版本号或锁文件哈希。使用
  `actions/cache` 时，像 `deps-${{ hashFiles('Package.resolved') }}` 这样的键
  会在每次更改时创建一个新条目，而 `restore-keys` 会回退到较旧的
  条目。而在这里，新键意味着一个新的空卷：每次更改后的第一个作业
  都会冷启动，旧卷则会一直保留直到过期。请保持键
  不变，让你的工具来更新内容；包管理器会重用任何
  仍然有效的内容。
- **无部分匹配。** 没有恢复键。尚未
  保存过的键初始为空。
- **以 `tuist-` 开头的键被保留** 给 Tuist 自身的缓存使用，并且
  在挂载卷之前会被拒绝。
- **主动重置。** 当你希望作业从空状态开始时，
  请更改键或删除卷。
- **将 `tuist-` 键留给 Tuist。** 托管缓存使用以
  `tuist-` 开头的键，因此请为你自己的卷选择其他名称。

在 Linux 上，路径被挂载为普通目录，因此工具可以使用其常规位置，
例如 `deps`、, `_build` 和 `node_modules`。请保留常规的 `.gitignore` 规则。
在 macOS 上，路径是符号链接：请使用下载缓存，例如 `~/.npm`、;
`node_modules`，以及替换其缓存目录的工具，
这些不受支持。请在 `.gitignore` 中忽略没有尾部斜杠的工作区链接。.

## 保存更改 {#saving-changes}

托管缓存和自定义卷会保存来自
你自己仓库中任何分支的成功作业的更改：

| 提供商 | 保存更改的作业 |
| --- | --- |
| GitHub Actions | 来自仓库自身的推送、定时任务、手动触发、拉取请求和合并队列作业 |
| Buildkite | 流水线仓库的 Webhook 和定时构建，包括其拉取请求 |
| GitLab CI | 项目的推送、定时和 Web 流水线，以及当连接具有 <.localized_link href="/guides/features/runners/ci-providers/gitlab-ci#merge-request-pipelines">API 访问令牌</.localized_link> 时其自身的合并请求流水线 |

其他作业可以使用缓存，但其更改会被丢弃。这些作业包括
来自 fork 的拉取请求、构建 fork 拉取请求的合并队列作业，
`pull_request_target` 作业、从
API 或控制台、来自 fork 的 GitLab 合并请求、合并列车
构建其中之一的流水线、无 API 访问令牌的 GitLab 合并请求，以及 Buildkite 和 GitLab 的标签构建。在 GitHub Actions 上，
标签推送的作业会像分支推送的作业一样进行保存。未更改卷的作业会保留已保存的
版本。你可以在运行器配置文件中缩小保存的分支范围；请参阅
[选择保存的分支](#choose-which-branches-save).

并发作业独立运行；不同作业的更改不会合并。
切勿缓存凭据或不可替代的数据。

### 选择保存的分支 {#choose-which-branches-save}

你可以更改保存托管缓存和自定义卷的分支。打开
**运行器 → 配置文件**, ，编辑你的作业使用的配置文件，并展开 **保存缓存
来源**. 作业使用其请求的配置文件：在 GitHub Actions 的 `runs-on:` 中，作为
Buildkite 上的队列，或在 GitLab CI 的 `tags:` 中。这些设置适用于
该配置文件中作业使用的每个卷，包括后续创建的卷。

![运行器配置文件表单展开了“保存缓存来源”部分，其中“默认分支”已开启，并添加了 develop 和 release/* 作为额外分支](/images/guides/features/runners/save-cache-from.png)

默认情况下，仓库中每个成功的作业都会保存其更改。若要仅从
某些分支保存，请开启 **限制为特定分支**:

- **默认分支** 允许每个仓库默认分支上的作业进行保存。将其
  关闭，则仅从额外分支保存。
- 在 **额外分支**, 下，添加最多 20 个也会保存的分支名称。使用
  `*` 作为通配符：`release/*` 匹配 `release/1.0`.

列在 [保存更改](#saving-changes) 在以下情况保存更改：
分支匹配时。在 GitHub Actions 的 push 和手动触发运行中，名称匹配的 tag
也会被匹配。

开启 **限制为特定分支** 后，GitHub Actions 合并队列作业仅保存
当有额外分支命名该队列时，如 `gh-readonly-queue/*` 所做的那样；单独的 `*`
并不包含它们。当任何排队的拉取
请求来自 fork，或者当 Tuist 无法向 GitHub 确认
没有任何请求来自 fork。

其他分支上的作业仍可使用缓存，但其更改会被
丢弃。从不保存的作业（如 fork 的拉取请求）即使在匹配的分支上也不会
保存。缩小这些设置范围或删除配置文件
会丢弃其不再允许的待处理更改；已删除的配置文件将回退到
从每个分支保存。

## 容量与保留期 {#capacity-and-retention}

Xcode 缓存初始为 **30 GB**. 模块缓存、Gradle 缓存以及
每个自定义卷初始为 **20 GB**. 设置大小以赋予缓存或卷
其他容量，即 `1gb` 到 `100gb` 之间的整数 GB 值:

::: code-group

```yaml [GitHub Actions]
- uses: tuist/xcode-cache@v1
  with:
    size: 50gb
- uses: tuist/module-cache@v1
  with:
    size: 40gb
```

```yaml [Buildkite]
plugins:
  - tuist/xcode-cache#v1:
      size: 50gb
  - tuist/module-cache#v1:
      size: 40gb
```

```yaml [GitLab CI]
build:
  variables:
    TUIST_XCODE_CACHE_SIZE: 50gb
    TUIST_MODULE_CACHE_SIZE: 40gb
```
<!-- -->
:::

Gradle 缓存和自定义卷接受相同的 `size` 输入
(`TUIST_GRADLE_CACHE_SIZE` 和 `TUIST_VOLUME_SIZE` 在 GitLab CI 中，`--size` 用于
`tuist-cache-volume`).
较大的大小会在下一个作业中扩展卷并保留其内容。较
小的大小则在卷下次被删除或过期后生效。当作业请求
同一缓存的不同大小时，将应用最大值，因此请在
一处声明每个大小。

它们全部在 **7 天未被作业挂载后过期**, ，下一个作业
在过期后将从空卷开始。Tuist 会修剪 Xcode 和模块
缓存以适应其容量，并且 Gradle 缓存步骤会让 Gradle 移除
每个任务首次构建后闲置七天的条目。

自定义卷不会修剪旧依赖项：请使用工具的清理设置
以保持较小体积。对已满卷的写入可能会导致作业失败。当保存的
内容达到 **80%** 的卷容量且作业在
它们，下一个任务将从空卷开始，其更改将开启一个新的
保存的状态。

## 检查和删除卷 {#inspecting-and-clearing-volumes}

打开 **运行器 → 卷** 查看已用空间、缓存命中率和任务历史。
Xcode、模块和 Gradle 缓存也会显示在此处。

账户管理员可以选择 **删除卷** 来移除某个卷及其
已保存的内容。正在运行的任务会保留其私有副本，但无法将其保存
回去，后续使用相同键的任务将从空卷开始。
已删除的卷将不再显示在列表中。

若要通过终端或工作流删除卷，请查找其 ID 并将其传递给
`tuist runner volume delete`:

```bash
tuist runner volume list --account my-org --name gradle-build-cache --json
tuist runner volume delete <volume-id> --account my-org --yes
```

同一操作还可通过
[API](https://tuist.dev/api/docs#tag/runners) 以 `DELETE /api/accounts/{account_handle}/runners/volumes/{volume_id}` 的形式执行
以及通过 [MCP 服务器](/guides/features/agentic-coding/mcp) 调用
`delete_runner_volume`。以上方式均需要账户管理员权限或具有
`account:runners:write` 权限范围的令牌。
