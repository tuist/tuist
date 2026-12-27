---
{
  "title": "Docker",
  "titleTemplate": ":title · Runners · Features · Guides · Tuist",
  "description": "在 Tuist Runners 上使用 Docker：建置並執行容器、容器作業、服務容器、私人註冊表，以及在作業之間保留映像的映像快取。"
}
---
# Docker {#docker}

Linux 執行器已內建可直接使用的 Docker。每個作業在其虛擬機器內都有專屬的 Docker 常駐程式，且已預先安裝 `docker` CLI、Buildx 與 Compose。無需設定 action，也無需 `sudo` 權限。.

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
> macOS 執行器不提供 Docker 常駐程式。若作業需要 Docker，請使用 Linux <.localized_link href="/guides/features/runners/profiles">設定檔</.localized_link>。

## 在容器中執行作業 {#running-a-job-in-a-container}

將 `container` 指向作業應執行的映像檔。Tuist 會拉取該映像檔，並在其中的每個步驟內執行：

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

`services` 的運作方式與在 GitHub 託管的執行器上相同。服務可透過其對應的連接埠在 `localhost` 上存取：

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

## 私人註冊表 {#private-registries}

在拉取或推送之前，請使用註冊表專屬的登入 action 或 `docker login` 進行驗證：

```yaml
      - uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - run: docker pull ghcr.io/my-org/android-ci:latest
```

若是作業層級的 `container`，請改透過 `credentials` 金鑰傳遞相同的憑證，如上方範例所示。

## 映像快取 {#image-cache}

在 GitHub Actions 中，每個儲存庫會在作業之間保留 Docker 映像快取。
作業會從該儲存庫先前作業
拉取並建置的映像與建置快取開始，因此作業容器、服務容器、`docker pull` 和
`docker build` 會重複使用圖層，而不需要重新下載或建置。

一旦儲存庫有使用 Docker 的作業，快取就會附加。第一個作業
開始時是空的，其後的作業才會獲得快取。Fork 的 Pull Request 永遠不會獲得
快取。

### 哪些作業會儲存快取 {#which-jobs-save-the-cache}

只有儲存庫
預設分支上成功的 push、schedule 和 manual-dispatch 作業會將其變更儲存至映像快取。所有其他作業（包括
Pull Request 作業和其他分支上的作業）會從已儲存的快取開始，但
其變更會被捨棄。這比
<.localized_link href="/guides/features/runners/cache-volumes#saving-changes">快取磁碟區</.localized_link>:
儲存映像快取的作業會控制寫入它的 Docker 常駐程式，因此
只有預設分支作業會被信任來變更所有後續作業的執行內容。

如果 runner 設定檔限制了哪些分支可以儲存並關閉了 **預設
分支**, ，則沒有作業會儲存映像快取。當兩個預設分支作業在
差不多相同的時間完成時，它們的映像會合併至已儲存的快取中。

### 保留的內容 {#what-carries-over}

映像圖層和建置快取會保留；標籤則不會。在每個作業結束時，
Tuist 會移除已快取映像的註冊表標籤以及所有容器、磁碟區和
網路。後續使用映像的作業仍會使用該作業的憑證向其註冊表查詢標籤
指向的內容，並僅下載它尚未
擁有的圖層。若要使用先前作業建置的映像，請重新建置它：有了
快取，未變更的步驟會來自建置快取。

### 限制 {#limits}

- 每個儲存庫已儲存的快取會保留約 **26 GB**, ，其中建置
  快取最多使用約 **10 GB**. 。當容量較滿時，最近最少使用的
  映像會優先被清除。
- 沒有任何作業拉取、執行或建置達 **14 天** 的映像會被移除。
- 沒有任何作業使用的快取若超過 **7 天** 就會過期，而下一個作業會以
  空白狀態開始。
- 當較新的映像檔尚未送達
  執行器時，作業可能會從稍舊的副本開始。

映像檔快取不計入計費的快取儲存空間。它們會顯示為 **映像檔
快取** 位於 **執行器 → 磁碟區**, ，其中 **映像檔** 分頁會列出快取
的內容，且管理員可以將其刪除。若要關閉此快取，請編輯執行器
的設定檔，位於 **執行器 → 設定檔** 並關閉 **映像快取**.

### 建置映像檔 {#building-images}

使用預設的 `docker` 驅動程式進行建置，以便建置作業使用映像檔快取。直接執行
`docker build`，或使用 `docker/build-push-action` 而不使用
`docker/setup-buildx-action`，或搭配 `driver: docker`:

```yaml
      - uses: docker/build-push-action@v6
        with:
          context: .
          tags: my-app:latest
```

映像檔會直接存入作業的映像檔儲存區，因此不需要 `load: true`。請勿
設定 `cache-from: type=gha` 或 `cache-to: type=gha`：`docker` 驅動程式不
支援這些選項，且映像檔快取已保留所有層。

`docker/setup-buildx-action` 預設會建立 `docker-container` 建置器。
該建置器會將快取儲存在每個作業具有新名稱的容器中，因此它
每次都會以空白狀態開始，且不會使用映像檔快取。僅在需要
`docker` 驅動程式所缺乏的功能（如多平台建置）時才使用它，並將其與
Registry 或 `gha` 快取搭配使用。

對於建置內部的相依性下載和編譯器快取，請使用 BuildKit 快取
掛載。即使步驟的輸入
變更，其內容仍會保留在建置快取中，因此變更其中一個相依性不會重新下載其餘部分：

```dockerfile
# syntax=docker/dockerfile:1
FROM node:22
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci
COPY . .
RUN npm run build
```

快取掛載會計入 10 GB 的建置快取限制。

## 映像檔拉取 {#image-pulls}

Docker Hub 的拉取請求會透過 Tuist 營運的穿透式快取提供服務，因此作業不會消耗 Docker Hub 的匿名速率限制。來自其他註冊表的映像檔則會直接拉取。

若需在原生作業或容器作業中使用持久的相依性目錄，請參閱<.localized_link href="/guides/features/runners/cache-volumes">快取磁碟區指南</.localized_link>.
