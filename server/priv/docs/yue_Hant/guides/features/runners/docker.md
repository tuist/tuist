---
{
  "title": "Docker",
  "titleTemplate": ":title · Runners · 功能 · 指南 · Tuist",
  "description": "喺 Tuist Runners 上使用 Docker：建置同執行容器、容器作業、服務容器、私有 registry，以及喺作業之間保留 image 嘅 image 快取。"
}
---
# Docker {#docker}

Linux Runners 預先安裝好 Docker 並可直接使用。每個作業都會喺作業嘅虛擬機內有自己獨立嘅 Docker daemon，而且 `docker` CLI、Buildx 同 Compose 都已預先安裝。你唔需要設定 action，亦唔需要 `sudo`.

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
> **僅限 Linux**
>
> macOS Runners 唔會提供 Docker daemon。如果作業需要 Docker daemon，請使用 Linux <.localized_link href="/guides/features/runners/profiles">profile</.localized_link>。

## 喺容器中運行作業 {#running-a-job-in-a-container}

將 `container` 指向你作業要運行嘅映像。Tuist 會拉取該映像並喺入面運行每個步驟：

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

## 服務容器 {#service-containers}

`services` 嘅運作方式同 GitHub-hosted runners 一樣。你可以透過映射嘅端口喺 `localhost` 存取服務：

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

## 私人 Registry {#private-registries}

喺拉取或推送之前，請使用 Registry 自己嘅登入 action 或 `docker login` 進行身份驗證：

```yaml
      - uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - run: docker pull ghcr.io/my-org/android-ci:latest
```

對於作業層級嘅 `container`，請改為透過 `credentials` 鍵傳遞相同嘅憑證，就如上方嘅例子一樣。

## Image 快取 {#image-cache}

喺 GitHub Actions 上，每個 repository 都會喺 job 之間保留 Docker image 快取。
job 開始時會使用 repository 之前嘅 job
拉取同建置嘅 image 同 build cache，所以 job container、service container、`docker pull` 同
`docker build` 會重用 layer，而唔係重新下載或建置。

一旦 repository 有 job 使用咗 Docker，快取就會生效。首個 job
開始時係空嘅，之後嘅 job 先會獲得快取。Fork pull request 永遠唔會獲得
快取。

### 邊啲 job 會儲存快取 {#which-jobs-save-the-cache}

只有 repository
default branch 上成功嘅 push、schedule 同 manual-dispatch job 先會將更改儲存到 image 快取。其他所有 job，包括
pull request job 同其他 branch 上嘅 job 都會從已儲存嘅快取開始，但
佢哋嘅更改會被丟棄。呢個範圍比
<.localized_link href="/guides/features/runners/cache-volumes#saving-changes">快取 volume</.localized_link>:
儲存 image 快取嘅 job 會控制寫入快取嘅 Docker daemon，所以
只有 default-branch job 先會被信任去更改每個後續 job 執行嘅內容。

如果 runner profile 限制邊啲 branch 可以儲存，並關閉 **Default
branch**, 設定，就冇 job 會儲存 image 快取。當兩個 default-branch job 同時完成
時，佢哋嘅 image 會合併到已儲存嘅快取中。

### 會保留邊啲內容 {#what-carries-over}

Image layer 同 build cache 會保留；tag 就唔會。每個 job 結束時，
Tuist 會移除快取 image 嘅 registry tag，以及所有 container、volume 同
network。之後使用 image 嘅 job 仍然會向其 registry 查詢 tag
指向邊度，並使用該 job 嘅憑證，只下載佢冇嘅
layer。要使用之前 job 建置嘅 image，請重新建置：有咗
快取後，冇更改嘅 step 會來自 build cache。

### 限制 {#limits}

- 每個 repository 儲存嘅快取會保留大約 **26 GB**, ，其中 build
  cache 最多使用大約 **10 GB**. 。當容量較滿時，最久未使用嘅
  image 會優先被移除。
- 冇 job 拉取、執行或建置超過 **14 日** 嘅 image 會被移除。
- 任何 job 都冇用過嘅快取，如果超過 **7 日** 就會過期，而下一個 job 開始時
  就會係空嘅。
- 如果新版本仲未送到
  runner，job 可能會用稍為舊少少嘅副本開始。

Image 快取唔會計入收費快取儲存空間。佢哋會顯示為 **Image
快取** 喺 **Runners → Volumes**, 入面嘅 **Images** 分頁會列出快取
儲存咗咩內容，管理員可以喺度刪除。要關閉快取，請編輯
入面嘅 runner **Runners → Profiles** 並關閉 **Image 快取**.

### 建立 Image {#building-images}

使用預設嘅 `docker` driver 進行 build，令 build 可以使用 image 快取。直接執行
`docker build` 直接，或使用 `docker/build-push-action` 而無需
`docker/setup-buildx-action`，或配合 `driver: docker`:

```yaml
      - uses: docker/build-push-action@v6
        with:
          context: .
          tags: my-app:latest
```

Image 會直接放入 job 嘅 image store，所以唔需要 `load: true`。唔好
設定 `cache-from: type=gha` 或 `cache-to: type=gha`：因為 `docker` driver 唔
支援呢啲參數，而且 image 快取已經會保留 layers。

`docker/setup-buildx-action` 預設會建立一個 `docker-container` builder。
嗰個 builder 會將快存放喺一個每次 job 都有新名稱嘅 container 入面，所以
每次都會由空嘅狀態開始，唔會用到 image 快取。只有當你
需要 `docker` driver 冇嘅功能（例如多平台 build），先至好使用，並且要配合
registry 或者 `gha` 快取。

對於 build 入面嘅依賴下載同編譯器快取，請使用 BuildKit cache
mounts。即使 step 嘅 input
有變，佢哋嘅內容依然會保留喺 build 快取入面，所以改動一個依賴唔會令其他依賴重新下載：

```dockerfile
# syntax=docker/dockerfile:1
FROM node:22
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci
COPY . .
RUN npm run build
```

Cache mounts 會計入 10 GB 嘅 build 快取限制。

## 映像拉取 {#image-pulls}

Docker Hub 嘅拉取請求會透過 Tuist 運營嘅 pull-through cache 嚟處理，因此作業唔會消耗 Docker Hub 嘅匿名速率限制。來自其他 Registry 嘅映像會直接拉取。

如需了解原生作業或容器作業中嘅持久依賴目錄，請參閱<.localized_link href="/guides/features/runners/cache-volumes">快取磁碟區指南</.localized_link>.
