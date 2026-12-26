---
{
  "title": "Docker",
  "titleTemplate": ":title · 运行器 · 功能 · 指南 · Tuist",
  "description": "在 Tuist Runners 上使用 Docker：构建和运行容器、容器作业、服务容器、私有注册表，以及在作业之间保留镜像的镜像缓存。"
}
---
# Docker {#docker}

Linux 运行器预装了开箱即用的 Docker。每个作业在自身的虚拟机内拥有独立的 Docker 守护进程，且已预装 `docker` CLI、Buildx 和 Compose。你无需使用 setup action，也无需 `sudo` 权限.

```yaml
jobs:
  build:
    runs-on: tuist-linux
    steps:
      - uses: actions/checkout@v4
      - run: docker build -t my-app .
      - run: docker run --rm my-app ./run-checks.sh
```

> [!NOTE]
> **仅限 Linux**
>
> macOS 运行器不提供 Docker 守护进程。对于需要 Docker 的作业，请使用 Linux <.localized_link href="/guides/features/runners/profiles">配置文件</.localized_link>。

## 在容器中运行作业 {#running-a-job-in-a-container}

将 `container` 指向作业应运行的镜像。Tuist 会拉取该镜像并在其中运行每个步骤：

```yaml
jobs:
  test:
    runs-on: tuist-linux
    container:
      image: ghcr.io/my-org/android-ci:latest
      credentials:
        username: ${{ github.actor }}
        password: ${{ secrets.GITHUB_TOKEN }}
    steps:
      - uses: actions/checkout@v4
      - run: ./gradlew test
```

## 服务容器 {#service-containers}

`services` 的工作方式与 GitHub 托管的运行器相同。服务可通过映射端口在 `localhost` 上访问：

```yaml
jobs:
  test:
    runs-on: tuist-linux
    services:
      postgres:
        image: postgres:16
        env:
          POSTGRES_PASSWORD: postgres
        ports:
          - 5432:5432
    steps:
      - uses: actions/checkout@v4
      - run: mix test
```

## 私有镜像仓库 {#private-registries}

在拉取或推送之前，使用镜像仓库自带的 login action 或 `docker login` 进行身份验证：

```yaml
      - uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - run: docker pull ghcr.io/my-org/android-ci:latest
```

对于作业级别的 `container`，请改为通过 `credentials` 键传递相同的凭据，如上述示例所示。

## 镜像缓存 {#image-cache}

在 GitHub Actions 中，每个仓库在作业之间保留 Docker 镜像缓存。
作业开始时，会使用仓库早期作业
拉取和构建的镜像及构建缓存，因此作业容器、服务容器、`docker pull` 和
`docker build` 会复用层，而不是重新下载或构建。

一旦仓库有使用过 Docker 的作业，缓存就会附加。第一个作业
开始时为空，其后的作业会获得缓存。Fork 的拉取请求永远不会
获得缓存。

### 哪些作业会保存缓存 {#which-jobs-save-the-cache}

只有仓库默认分支上成功的 push、schedule 和手动触发作业
才会将其更改保存到镜像缓存。其他所有作业（包括
拉取请求作业和其他分支上的作业）都从已保存的缓存开始，但
其更改会被丢弃。这比
<.localized_link href="/guides/features/runners/cache-volumes#saving-changes">缓存卷</.localized_link>:
的范围更窄。保存镜像缓存的作业控制着写入它的 Docker 守护进程，因此
只有默认分支作业才被信任来更改后续所有作业运行的内容。

如果运行器配置文件限制了保存的分支并关闭了 **默认
分支**, ，则没有作业会保存镜像缓存。当两个默认分支作业
几乎同时完成时，它们的镜像会合并到已保存的缓存中。

### 保留的内容 {#what-carries-over}

镜像层和构建缓存会保留；标签不会。在每个作业结束时，
Tuist 会移除缓存镜像的注册表标签以及所有容器、卷和
网络。后续使用镜像的作业仍会向其注册表询问该标签
指向的内容，并使用该作业的凭据，仅下载它尚未
拥有的层。要使用之前作业构建的镜像，请重新构建它：借助
缓存，未更改的步骤将来自构建缓存。

### 限制 {#limits}

- 每个仓库保存的缓存限制在约 **26 GB**, ，其中构建
  缓存最多使用约 **10 GB**. 。当缓存更满时，最近最少使用的
  镜像会优先被清除。
- 在 **14 天** 内没有被任何作业拉取、运行或构建的镜像会被移除。
- 如果某个缓存在 **7 天** 内未被任何作业使用，则会被清除，下一个作业启动时
  将为空。
- 当较新的缓存尚未到达
  运行器时，作业可能会从稍旧的副本开始。

镜像缓存不计入收费的缓存存储空间。它们作为 **镜像
缓存** 显示在 **运行器 → 卷**, 下，其中 **镜像** 选项卡列出了缓存
中的内容，管理员可以将其删除。要关闭缓存，请编辑
下的运行器 **运行器 → 配置** 并关闭 **镜像缓存**.

### 构建镜像 {#building-images}

使用默认的 `docker` 驱动进行构建，以便构建过程使用镜像缓存。直接运行
直接 `docker build`，或不使用 `docker/build-push-action`
`docker/setup-buildx-action`，或使用 `driver: docker`:

```yaml
      - uses: docker/build-push-action@v6
        with:
          context: .
          tags: my-app:latest
```

。镜像会直接存入作业的镜像存储中，因此无需设置 `load: true`。不要
设置 `cache-from: type=gha` 或 `cache-to: type=gha`：`docker` 驱动不
支持这些选项，并且镜像缓存已经保留了各个层。

`docker/setup-buildx-action` 默认会创建一个 `docker-container` 构建器。
该构建器将缓存保存在一个容器中，并且每个作业都会使用一个新名称，因此它
每次都会从空状态开始，无法使用镜像缓存。仅在
需要 `docker` 驱动所缺乏的功能（如多平台构建）时才使用它，并将其
与镜像仓库或 `gha` 缓存结合使用。

对于构建过程中的依赖下载和编译器缓存，请使用 BuildKit 缓存
挂载。即使某个步骤的输入
发生变化，其内容仍会保留在构建缓存中，因此更改一个依赖项不会导致重新下载其他依赖项：

```dockerfile
# syntax=docker/dockerfile:1
FROM node:22
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci
COPY . .
RUN npm run build
```

缓存挂载计入 10 GB 的构建缓存限制。

## 镜像拉取 {#image-pulls}

Docker Hub 的拉取请求通过 Tuist 运行的穿透缓存提供服务，因此作业不会消耗 Docker Hub 的匿名速率限制。来自其他镜像仓库的镜像将直接拉取。

对于原生作业或容器作业中的持久化依赖目录，请参阅<.localized_link href="/guides/features/runners/cache-volumes">缓存卷指南</.localized_link>.
