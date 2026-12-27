---
{
  "title": "Grafana",
  "titleTemplate": ":title | 集成 | 指南 | Tuist",
  "description": "在 Grafana 中监控 Tuist 构建健康度、耗时以及缓存节省情况，并为团队配置告警。"
}
---

# Grafana 集成 {#grafana}

Tuist 数据源支持在 Grafana 中使用构建、测试和缓存指标，包括耗时、失败次数以及缓存节省的时间。你可以围绕团队关注的项目和指标构建仪表盘，或将 Tuist 指标与公司现有仪表盘中的其他数据源结合。使用 Grafana 的告警规则和通知渠道，在构建变慢或失败增加时及时通知团队。

## 可用指标 {#metric-definitions}

表格列出了可读标签及其查询标识符。构建健康度查询使用 `metric` 字段中的标识符；构建和测试耗时查询选择 `average`, `p50`, `p90` 或 `series` 字段中的 `p99`。

### 构建次数与可靠性

| 指标 | 标识符 | 衡量内容 |
| --- | --- | --- |
| 构建次数 | `builds` | 记录的构建次数。 |
| 成功构建 | `successful_builds` | 成功完成的构建。 |
| 失败的构建 | `failed_builds` | 失败的构建。 |
| 已取消构建 | `cancelled_builds` | 记录为已取消的构建。参见 [构建系统差异](#build-systems). |
| 构建成功率 | `success_rate` | 成功次数 ÷（成功次数 + 失败次数），以百分比表示。 |
| 失败或缓慢的构建 | `builds_needing_attention` | 失败或缓慢的构建，每次构建计为一次。 |

### 构建与测试耗时

| 指标 | 标识符 | 衡量内容 |
| --- | --- | --- |
| 平均耗时 | `average` | 所选运行的平均耗时。 |
| 中位数耗时 | `p50` | 运行耗时的第 50 百分位数。 |
| 第 90 百分位耗时 | `p90` | 90% 的运行耗时低于或等于该值。 |
| 第 99 百分位数耗时 | `p99` | 99% 的运行耗时低于或等于该值。 |
| 慢构建阈值 | `slow_build_threshold` | 第 90 百分位数耗时，或你设定的固定毫秒数限制。 |

测试耗时指标使用 Tuist 中记录的测试运行。慢构建阈值仅适用于构建：当构建耗时超过该阈值时，即视为慢构建。已取消的构建单独计算，不计入构建成功率。

### 缓存节省

| 指标 | 标识符 | 衡量内容 |
| --- | --- | --- |
| 累计节省的任务时间 (Gradle) | `cache_work_avoided` | 缓存命中所避免的预估任务执行时间总和。 |
| 报告累计任务时间的构建 | `cache_work_avoided_samples` | 具有完整预估数据的构建。 |
| 报告的缓存节省时间 | `cache_time_saved` | 报告的耗时节省总和。 |
| 报告缓存节省时间的构建 | `cache_time_saved_samples` | 具有有效节省数值的构建。 |

Gradle 插件会自动报告本地和远程任务缓存命中所避免的预估工作量。对于每个缓存任务，它会从 Gradle 存储的原始执行时间中减去任务的恢复时长，最小值为零。构建预估会将这些值相加。并行任务可能会重叠，因此这是累计任务时间，而非节省的构建耗时。已最新和跳过的任务不包含在内。

没有任务缓存命中的构建会报告零。如果任何缓存任务缺少原始计时、遥测数据不完整，或自定义元数据映射没有空间，插件将省略该预估值。旧版插件和其他构建系统不会报告此数据。请将报告数量与总构建数进行比较以检查覆盖率。

报告的耗时节省数据来自 `tuist.cache_time_saved_ms` 元数据。此指标与自动预估保持独立。

当没有构建报告时，缓存节省数据没有值。Struo 目前不记录此测量值。缓存命中率和未命中率无法通过此数据源获取。

### 表格

这些标识符是查询的 `queryType` 字段的值。

| 表格 | 查询类型 | 内容 |
| --- | --- | --- |
| 工作负载健康状态 | `buildWorkloads` | 构建数量、成功率、中位数和 90 分位耗时。 |
| 失败类别 | `buildFailureReasons` | 所有失败及按失败类别统计的数量。 |
| 最近失败的构建 | `buildRecentFailures` | 最近 100 次失败，包含指向 Tuist 的链接。 |

最近的失败包括开始时间、耗时、用户、分支和请求的任务。失败类别包括 `verification`, `infrastructure_tooling` 和 `unknown`.

工作负载摘要以及分支/工作负载值列表最多返回 1000 个值。构建健康状态变量查询使用过去 90 天的数据；旧版 Gradle 变量查询保留其现有的历史时间窗口。Bazel 显示工具报告的构建用户。其他集成显示与报告凭据关联的账户。历史 Bazel 和 Struo 运行，以及使用项目凭据报告的 Struo 运行，在未记录用户时将显示为未知。

在“构建运行”上使用“失败类别”筛选器来查找匹配的失败。该类别显示在构建详情中，并带有解释其含义的信息提示；默认概览和“构建运行”表保留其现有列。成功、取消和未完成的构建没有失败类别。Gradle 的缓存分析卡和构建详情显示累计节省的任务时间；工具提示解释了预估值以及并行任务的影响。缓存小组件使用相同的筛选器将所选范围与紧接在前的等长周期进行比较。比较是中立的：较大的总数可能反映了更多的构建。缺少先前的预估值时不显示比较；记录的零基线显示绝对增加量而非百分比。

## 标准仪表盘 {#what-you-can-query}

导入 [构建健康状态仪表盘](https://github.com/tuist/tuist/blob/main/grafana-datasource/src/dashboards/build-health.json)，然后选择你的数据源和项目。它包括构建数量、成功率、中位数和 90 分位耗时、慢构建阈值、中立的失败或慢构建数量、分组的缓存节省和报告覆盖率，以及三个失败和工作负载表。根据需要为其他可用指标添加面板。自动慢阈值是所选周期自身的 90 分位数；超过该阈值的构建不一定表示回归。为耗时目标警报设置固定阈值。缓存面板优先显示 Gradle 的自动累计任务时间预估值及其覆盖率，其次是明确报告的耗时节省及其覆盖率。

## 构建系统 {#build-systems}

构建健康状态查询和标准仪表盘支持 Bazel、Cargo、Struo、Gradle 和 Xcode。Tuist 从你的项目中选择构建系统。构建健康状态查询或标准仪表盘目前不支持混合项目。

| 构建系统 | 工作负载 | 取消报告 | 缓存节省 |
| --- | --- | --- | --- |
| Bazel | 命令 | 退出码 8，`run` 除外 | 需要自定义元数据 |
| Cargo | 命令 | 不作区分；计数为零 | 耗时节省需要自定义元数据；避免的编译器工作不计入耗时节省 |
| Struo | 命令类型 | 记录的取消原因 | 未记录 |
| Gradle | 任务组 | 报告的取消 | 自动估算避免的工作量；耗时节省需要自定义元数据 |
| Xcode | Scheme | 不作区分；计数为零 | 需要自定义元数据 |

处理中的记录和未完成的运行将被排除。Bazel 包括 build、test、run 和 coverage 命令。Struo 包括已完成的 build、test 和通用运行。Cargo 包括诸如 `build` 等构建命令, `check` 和 `test-build`；旧版测试执行报告不包含在构建健康度中。Cargo 最近的失败在可用时使用记录的开始时间，否则回退到插入时间；缺失的时长保持不可用，而不是零。

Gradle 将任务按优先级顺序分组为插桩测试、单元测试、lint/检查、assemble/package 或其他。每次构建属于一个工作负载。自定义元数据可以覆盖 Xcode、Bazel、Cargo 和 Gradle 的工作负载。

### 失败类别

| 类别 | 含义 | 记录的证据 |
| --- | --- | --- |
| `verification` | 代码编译、链接、测试或检查失败。 | Gradle 验证或编译异常及已知的失败任务类型；Xcode 编译器和链接器问题；Bazel 结构化的非零编译器/测试操作结果；Cargo 记录的 rustc 编译失败；Struo 测试失败或明确声明为编译、链接、测试、lint 或检查的失败操作。 |
| `infrastructure_tooling` | 由于工具、依赖或环境故障，构建无法正常进行。 | Gradle 配置、依赖解析、输入/输出或内存故障；Bazel 结构化基础架构故障和 [记录的退出码](https://bazel.build/run/scripts)；Struo 基础架构操作错误。 |
| `unknown` | 报告未包含足够的证据来对失败进行分类。 | 任意命令、缺失的诊断信息以及缺少结构化证据的旧报告。 |

Gradle 配置阶段的失败（包括构建脚本中的错误）被归入基础架构/工具类别，因为任务执行无法继续。

没有明确类别元数据或记录的 rustc 编译失败的 Cargo 失败保持为 `unknown`；单独的 `check` 或 `test-build` 命令失败不足以确立为验证失败。Cargo 任务重用计数器和估算避免的编译器工作量永远不会提供耗时缓存节省或 Gradle 的累积任务时间指标。

显式的 `tuist.failure_category` 元数据会覆盖自动分类。否则，当构建中同时出现两者时，基础架构证据优先于验证证据。失败的任意脚本不会被假定为编译器或测试失败。历史报告可以使用 Tuist 已存储的证据，但新的报告器字段不会回填缺失的信息。自动报告器元数据使用现有 20 条自定义元数据限制内的可用空间。

`buildFailureReasons` 响应保留其 `all` 行以兼容。标准仪表板将该总数从失败类别图表中过滤掉，并单独显示总失败数。旧版 `gradleFailureReasons` 查询保留其原有的三个类别行。

## 查询选项 {#query-options}

数值查询使用以下 `queryType` 值：

| 查询 | 查询类型 |
| --- | --- |
| 构建健康度 | `buildHealth` |
| Xcode 构建时长 | `buildDuration` |
| 测试时长 | `testDuration` |

`resultMode` 字段控制结果的返回方式：

| 结果 | 值 | 行为 |
| --- | --- | --- |
| 时间序列 | `series` | 每个区间一个值。 |
| 整个周期 | `total` | 根据范围内所有运行计算得出的一个值。 |

过滤标签映射到以下查询字段：

| 过滤器 | 查询字段 | 适用于 |
| --- | --- | --- |
| 环境 | `environment` | 所有查询 |
| 分支 | `gitBranch` | 构建健康度查询和表格 |
| 工作负载 | `workload` | 构建健康度查询和表格 |
| 状态 | `status` | 构建健康度查询、表格和 Xcode 时长 |
| Scheme | `scheme` | Xcode 构建和测试时长 |
| 配置 | `configuration` | Xcode 构建时长 |
| 构建类型 | `category` | Xcode 构建时长 |

环境值为 `any`, `ci`（自动构建）和 `local`。状态值为 `success`, `failure`，对于构建健康度查询还包括 `cancelled`；省略该值则包含所有状态。构建类型值为 `clean` 和 `incremental`；省略该值则包含两者。

空的构建健康度区间计数为零，且没有平均时长、时长百分位数或成功率值。慢构建阈值仍使用完整的选定范围。单独的测试时长查询对空的时间序列区间返回零。整个周期的百分位数是根据运行计算的，而不是根据区间百分位数计算的。构建健康度百分位数使用精确聚合；单独的 Xcode 和测试时长查询使用近似百分位数。

构建健康度时间序列在选定范围的起点放置一个部分的首个桶，以便其保持可见。旧版 Gradle 查询保留其原始的桶时间戳。

所有查询接受最多 366 天的日期范围。它们的边界和时间戳有所不同：

| 查询 | 使用的时间戳 | 范围边界 |
| --- | --- | --- |
| 构建健康度：Xcode、Bazel、Cargo、Gradle | 记录插入时间 | 包含起点，不包含终点 |
| 构建健康度：Struo | 运行开始时间 | 包含起点，不包含终点 |
| Xcode 构建时长 | 记录插入时间 | 不包含起点和终点 |
| 测试时长 | 记录的运行时间 | 包含起点和终点 |

### 仪表盘变量

将仪表盘变量用于项目和受支持的筛选器。分支和工作负载变量使用以下查询：

| 变量 | 查询 |
| --- | --- |
| 分支 | `buildBranches account/project` |
| 工作负载 | `buildWorkloads account/project` |

筛选器接受一个精确值。对于分支和工作负载变量，请将“全部”选项的自定义值设置为 `__tuist_all__`。其他筛选器使用其内置的“任意”选项或空值。不支持多选和正则表达式。

## 上报自定义元数据 {#custom-metadata}

Xcode、Bazel、Cargo 和 Gradle 构建接受以下可选元数据值：

| 键 | 接受的值 |
| --- | --- |
| `tuist.workload` | 用于替换默认分组的工作负载名称。 |
| `tuist.failure_category` | `verification` 或 `infrastructure_tooling`. |
| `tuist.cache_work_avoided_ms` | 仅限 Gradle。自动上报的避免工作量估算，以整数毫秒为单位，最长 365 天。 |
| `tuist.cache_time_saved_ms` | 0 到 31,536,000,000（365 天）之间的整数毫秒。 |

通过构建集成的自定义元数据配置提供这些值：

```json
{
  "custom_metadata": {
    "values": {
      "tuist.workload": "Release verification",
      "tuist.failure_category": "verification",
      "tuist.cache_time_saved_ms": "12000"
    }
  }
}
```

仅当你拥有该构建的耗时测量值或有记录的估算值时，才上报缓存节省时间。当任务并发运行时，仅凭缓存命中和累计任务时长无法确定实际节省的耗时。缺失的缓存节省时间将保持未知。缺失的失败类别元数据将回退到已记录的证据，如下文 [构建系统](#build-systems)。数据保留策略不变。

## 告警与 Slack {#alerts-and-slack}

使用数值指标创建 Grafana 托管的告警规则。例如：

| 指标 | 标识符 | 示例条件 |
| --- | --- | --- |
| 构建成功率 | `success_rate` | 低于 99% |
| 失败的构建 | `failed_builds` | 大于零 |
| 第 90 百分位耗时 | `p90` | 超出团队耗时限制 |

使用 **整个周期** 用于获取评估窗口内的单个值，或将时间序列缩减为单个值。在“整个周期”模式下进行耗时查询时，请选择一个序列。

- 使用固定的项目和过滤值。在后台告警评估期间，仪表盘变量不可用。
- 对告警使用数值查询。要监控工作负载，请将构建健康查询过滤到该工作负载。
- 设置规则在无构建或无上报缓存节省数据的间隔期间的无数据行为。

配置 [Slack 联系点](https://grafana.com/docs/grafana/latest/alerting/configure-notifications/manage-contact-points/integrations/configure-slack/) 并通过 Grafana 的通知策略将规则路由到该联系点。Grafana 负责发送通知并存储 Slack 凭据。

## 升级现有仪表盘 {#upgrading}

现有的耗时面板会保留其查询、过滤器、序列名称和单位。已保存的 Gradle 健康面板和变量也可继续正常工作。

单独导入标准仪表盘以使用共享的构建健康查询。现有仪表盘不会自动迁移。共享查询需要提供构建健康端点的 Tuist 服务器；现有的耗时查询仍可在旧版服务器上运行。

## 要求 {#requirements}

- Grafana 10.4 或更高版本。
- 具有读取所需图表项目和指标权限的 Tuist 令牌。请参阅 [身份验证](#authentication) 下文。

## 身份验证 {#authentication}

使用<.localized_link href="/guides/server/authentication#account-tokens">账户令牌</.localized_link>进行仪表盘和后台告警评估。授予 `project:builds:read` 权限以获取构建指标，授予 `project:tests:read` 权限以获取测试耗时，并限制对需要绘制图表的项目的访问。仅需授予所使用指标的权限范围。请按照<.localized_link href="/guides/server/authentication#creating-an-account-token">令牌创建说明</.localized_link>生成令牌。

该集成还接受用于其所属项目的现有项目令牌，以及具有用户读取权限的<.localized_link href="/guides/server/authentication#as-a-user">用户访问令牌</.localized_link>。用户访问令牌的生命周期较短。Grafana 会存储你提供的令牌，不会刷新它或重用你本地的 Tuist 登录状态；请在令牌过期时进行更换。账户令牌允许你独立于用户的登录会话来控制项目访问、权限和过期时间。

## 配置 {#configuration}

添加数据源并设置：

| 字段 | 已保存设置 | 备注 |
| --- | --- | --- |
| 服务器 URL | `jsonData.url` | 默认为 `https://tuist.dev`. |
| 令牌 | `secureJsonData.apiToken` | Tuist 持有者令牌，加密存储。 |

选择 **保存并测试** 以检查连接。Grafana 会列出可访问的项目，然后针对第一个项目检查构建和测试的读取权限。

## 安装 {#installation}

### 从 Grafana 目录 {#from-the-grafana-catalog}

发布后，可像其他数据源一样通过以下路径安装： **连接 → 添加新连接 → Tuist**, 或使用 `grafana-cli plugins install tuist-metrics-datasource`.

### 发布前（自托管 Grafana） {#before-it-is-published-self-hosted-grafana}

插件在通过目录审核前处于未签名状态。在自托管实例中，你可以：

- **允许未签名** - 将 `tuist-metrics-datasource` 添加到 `allow_loading_unsigned_plugins`（或 `GF_PLUGINS_ALLOW_LOADING_UNSIGNED_PLUGINS=tuist-metrics-datasource`），并将构建好的插件放入插件目录。
- **进行私有签名** 为你的实例签名 - `npm run sign -- --rootUrls https://grafana.example.com`（URL 必须与实例的 `root_url` 匹配），然后分发 zip 文件。

[Grafana Cloud 要求使用目录中的插件](https://grafana.com/docs/grafana-cloud/learn-and-build/get-started/learn/find-and-use-plugins/) 且不支持未签名或手动上传的插件。
