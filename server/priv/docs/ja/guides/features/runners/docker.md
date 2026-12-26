---
{
  "title": "Docker",
  "titleTemplate": ":title · Runners · 機能 · ガイド · Tuist",
  "description": "Tuist RunnersでDockerを使用します: コンテナのビルドと実行、コンテナジョブ、サービスコンテナ、プライベートレジストリ、およびジョブ間でイメージを保持するイメージキャッシュ。"
}
---
# Docker {#docker}

LinuxランナーにはDockerがすぐに使える状態で含まれています。各ジョブはジョブの仮想マシン内で独自のDockerデーモンを持ち、`docker` CLI、Buildx、Composeが事前にインストールされています。セットアップアクションや`sudo`は必要ありません。.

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
> **Linuxのみ**
>
> macOSランナーはDockerデーモンを提供しません。Dockerデーモンが必要なジョブには、Linuxの<.localized_link href="/guides/features/runners/profiles">プロファイル</.localized_link>を使用してください。

## コンテナ内でのジョブの実行 {#running-a-job-in-a-container}

`container`をジョブを実行するイメージに向けます。Tuistがそれをプルし、すべてのステップをその内部で実行します。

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

## サービスコンテナ {#service-containers}

`services`はGitHubがホストするランナーと同じように動作します。サービスは、マッピングされたポートで`localhost`からアクセスできます。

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

## プライベートレジストリ {#private-registries}

プルまたはプッシュする前に、レジストリ独自のログインアクションまたは`docker login`で認証を行います。

```yaml
      - uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - run: docker pull ghcr.io/my-org/android-ci:latest
```

ジョブレベルの`container`の場合は、上記の例のように、代わりに`credentials`キーを通じて同じ認証情報を渡します。

## イメージキャッシュ {#image-cache}

GitHub Actionsでは、各リポジトリはジョブ間でDockerイメージキャッシュを保持します。
ジョブは、リポジトリの以前のジョブが
プルしてビルドしたイメージとビルドキャッシュで開始されるため、ジョブコンテナ、サービスコンテナ、`docker pull`、および
`docker build`は、レイヤーをダウンロードや再ビルドする代わりに再利用します。

キャッシュは、リポジトリでDockerを使用したジョブが実行されるとアタッチされます。その最初のジョブは
空の状態で開始され、その後のジョブがキャッシュを受け取ります。フォークからのプルリクエストは決して
受け取りません。

### キャッシュを保存するジョブ {#which-jobs-save-the-cache}

リポジトリの
デフォルトブランチでの成功したpush、schedule、manual-dispatchジョブのみが、イメージキャッシュに変更を保存します。それ以外のすべてのジョブ（
プルリクエストジョブや他のブランチのジョブを含む）は、保存されたキャッシュから開始されますが、
その変更は破棄されます。これは、
<.localized_link href="/guides/features/runners/cache-volumes#saving-changes">キャッシュボリューム</.localized_link>:
よりも狭い範囲です。イメージキャッシュを保存するジョブはそれを書き込むDockerデーモンを制御するため、
その後実行されるすべてのジョブの内容を変更できるのは、デフォルトブランチのジョブのみが信頼されます。

ランナープロファイルが保存するブランチを制限し、 **デフォルト
ブランチ**, をオフにすると、どのジョブもイメージキャッシュを保存しません。2つのデフォルトブランチのジョブが
ほぼ同時に終了した場合、それらのイメージは保存されたキャッシュにマージされます。

### 引き継がれるもの {#what-carries-over}

イメージレイヤーとビルドキャッシュは引き継がれますが、タグは引き継がれません。各ジョブの終了時に、
Tuistはキャッシュされたイメージのレジストリタグと、すべてのコンテナ、ボリューム、および
ネットワークを削除します。イメージを使用する後続のジョブは、そのタグが
何を指しているかをそのジョブの認証情報でレジストリに問い合わせ、持っていないレイヤーのみを
ダウンロードします。以前のジョブがビルドしたイメージを使用するには、再度ビルドします。
キャッシュにより、変更されていないステップはビルドキャッシュから提供されます。

### 制限 {#limits}

- 各リポジトリの保存されたキャッシュは、約 **26 GB**, に保持され、そのうちビルド
  キャッシュは最大約 **10 GB**. 使用されます。キャッシュがいっぱいになると、最も長く使用されていない
  イメージが先に削除されます。
- どのジョブでもプル、実行、ビルドされてから **14日** 経過したイメージは削除されます。
- どのジョブも使用しなかったキャッシュが **7日間** 期限切れとなり、次のジョブが
  空の状態で開始されます。
- 最新のキャッシュがまだ
  ランナーに届いていない場合、ジョブは少し古いコピーから開始されることがあります。

イメージキャッシュは課金対象のキャッシュストレージには含まれません。これらは **イメージ
キャッシュ** として **Runners → Volumes**, にあり、 **Images** タブにはキャッシュの
内容が一覧表示され、管理者が削除できます。キャッシュをオフにするには、ランナー
プロファイルを **Runners → Profiles** 配下で編集し、 **イメージキャッシュ**.

### イメージのビルド {#building-images}

ビルドでイメージキャッシュを使用できるように、デフォルトの `docker` ドライバーでビルドします。
`docker build` を直接使用するか、`docker/build-push-action` を使わずに
`docker/setup-buildx-action`、または `driver: docker` で:

```yaml
      - uses: docker/build-push-action@v6
        with:
          context: .
          tags: my-app:latest
```

イメージはジョブのイメージストアに保存されるため、`load: true` は不要です。
`cache-from: type=gha` や `cache-to: type=gha` は設定しないでください。`docker` ドライバーは
これらをサポートしておらず、イメージキャッシュがすでにレイヤーを保持しているためです。

`docker/setup-buildx-action` は、デフォルトで `docker-container` ビルダーを作成します。
このビルダーはキャッシュをジョブごとに新しい名前のコンテナに保持するため、
毎回空の状態で開始され、イメージキャッシュを使用しません。
`docker` ドライバーにない機能（マルチプラットフォームビルドなど）が必要な場合にのみ使用し、
レジストリまたは `gha` キャッシュと組み合わせてください。

ビルド内の依存関係のダウンロードやコンパイラのキャッシュには、BuildKit キャッシュ
マウントを使用します。これらはステップの入力が
変更されてもビルドキャッシュに保持されるため、1つの依存関係を変更しても他の依存関係を再度ダウンロードする必要はありません。

```dockerfile
# syntax=docker/dockerfile:1
FROM node:22
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci
COPY . .
RUN npm run build
```

キャッシュマウントは 10 GB のビルドキャッシュ制限にカウントされます。

## イメージのプル {#image-pulls}

Docker HubからのプルはTuistが運用するプルースルーキャッシュ経由で提供されるため、ジョブがDocker Hubの匿名レート制限を消費することはありません。他のレジストリのイメージは直接プルされます。

ネイティブジョブまたはコンテナジョブで永続的な依存関係ディレクトリを使用する場合は、<.localized_link href="/guides/features/runners/cache-volumes">キャッシュボリュームガイド</.localized_link>を参照してください。.
