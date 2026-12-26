---
{
  "title": "Docker",
  "titleTemplate": ":title · Runners · 기능 · 가이드 · Tuist",
  "description": "Tuist Runner에서 Docker 사용하기: 컨테이너 빌드 및 실행, 컨테이너 작업, 서비스 컨테이너, 비공개 레지스트리, 그리고 작업 간 이미지를 유지하는 이미지 캐시."
}
---
# Docker {#docker}

Linux 러너에는 바로 사용할 수 있는 Docker가 제공됩니다. 각 작업은 가상 머신 내부에서 자체 Docker 데몬을 할당받으며, `docker` CLI, Buildx, Compose가 사전 설치되어 있습니다. 설정 액션이 필요 없으며 `sudo`도 필요하지 않습니다..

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
> **Linux 전용**
>
> macOS 러너는 Docker 데몬을 제공하지 않습니다. Docker 데몬이 필요한 작업에는 Linux <.localized_link href="/guides/features/runners/profiles">프로필</.localized_link>을 사용하세요.

## 컨테이너에서 작업 실행하기 {#running-a-job-in-a-container}

`container`를 작업이 실행될 이미지로 지정하세요. Tuist가 이미지를 pull하여 모든 단계를 해당 이미지 내부에서 실행합니다:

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

## 서비스 컨테이너 {#service-containers}

`services`는 GitHub 호스팅 러너와 동일한 방식으로 작동합니다. 서비스는 매핑된 포트의 `localhost`에서 접근할 수 있습니다:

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

## 비공개 레지스트리 {#private-registries}

이미지를 pull하거나 push하기 전에 레지스트리의 자체 로그인 액션이나 `docker login`으로 인증하세요:

```yaml
      - uses: docker/login-action@v3
        with:
          registry: ghcr.io
          username: ${{ github.actor }}
          password: ${{ secrets.GITHUB_TOKEN }}
      - run: docker pull ghcr.io/my-org/android-ci:latest
```

작업 수준의 `container`의 경우, 위 예시와 같이 `credentials` 키를 통해 동일한 자격 증명을 전달하세요.

## 이미지 캐시 {#image-cache}

GitHub Actions에서는 각 저장소별로 작업 간 Docker 이미지 캐시가 유지됩니다. 
작업은 해당 저장소의 이전 작업들이 
가져오고 빌드한 이미지 및 빌드 캐시로 시작하므로, 작업 컨테이너, 서비스 컨테이너, `docker pull` 및 
`docker build`가 레이어를 다운로드하거나 다시 빌드하는 대신 재사용합니다.

캐시는 저장소에서 Docker를 사용한 작업이 한 번 실행되면 연결됩니다. 해당 첫 번째 작업은 
빈 상태로 시작하며, 그 이후의 작업들이 캐시를 물려받습니다. 포크의 풀 리퀘스트는 절대 
캐시를 받지 못합니다.

### 캐시를 저장하는 작업 {#which-jobs-save-the-cache}

저장소의 
기본 브랜치에서 성공적으로 완료된 push, schedule, manual-dispatch 작업만 이미지 캐시에 변경 사항을 저장합니다. 
풀 리퀘스트 작업이나 다른 브랜치의 작업을 포함한 그 외 모든 작업은 저장된 캐시에서 시작하지만, 
변경 사항은 폐기됩니다. 이는 
<.localized_link href="/guides/features/runners/cache-volumes#saving-changes">캐시 볼륨</.localized_link>:
에 비해 제한적입니다. 이미지 캐시를 저장하는 작업은 이를 기록하는 Docker 데몬을 제어하므로, 
이후의 모든 작업이 실행할 내용을 변경할 수 있는 작업은 기본 브랜치 작업뿐입니다.

러너 프로필에서 저장할 브랜치를 제한하고  **Default
브랜치**, 를 끄면, 어떤 작업도 이미지 캐시를 저장하지 않습니다. 두 개의 기본 브랜치 작업이 
비슷한 시점에 완료되면, 해당 작업들의 이미지는 저장된 캐시로 병합됩니다.

### 유지되는 항목 {#what-carries-over}

이미지 레이어와 빌드 캐시는 유지되지만, 태그는 유지되지 않습니다. 각 작업이 끝나면, 
Tuist는 캐시된 이미지의 레지스트리 태그와 모든 컨테이너, 볼륨 및 
네트워크를 제거합니다. 이미지를 사용하는 이후 작업은 해당 레지스트리에 태그가 
가리키는 위치를 해당 작업의 자격 증명으로 확인하고, 아직 가지고 있지 않은 레이어만 
다운로드합니다. 이전 작업에서 빌드한 이미지를 사용하려면 다시 빌드해야 합니다. 
캐시가 있으므로 변경되지 않은 단계는 빌드 캐시에서 가져옵니다.

### 제한 사항 {#limits}

- 각 저장소의 저장된 캐시는 약  **26GB**, 로 제한되며, 이 중 빌드 
  캐시는 최대 약  **10GB**. 를 사용합니다. 캐시가 가득 차면, 가장 최근에 사용되지 않은 
  이미지부터 삭제됩니다.
- 어떤 작업에서도 가져오거나, 실행하거나, 빌드하지 않은 지  **14일** 이 지난 이미지는 삭제됩니다.
- 어떤 작업에서도 사용하지 않은 지 **7일** 이 지나면 만료되며, 다음 작업은
  비어 있는 상태로 시작됩니다.
- 최신 버전이 아직
  러너에 도달하지 않았을 때 작업은 약간 오래된 사본으로 시작될 수 있습니다.

이미지 캐시는 과금 대상 캐시 스토리지에 포함되지 않습니다.  **이미지 
캐시** 로  **Runners → Volumes**,  아래에 표시되며, 여기서  **Images**  탭에 캐시
에 저장된 내용이 나열되며 관리자가 삭제할 수 있습니다. 캐시를 끄려면 
러너  **Runners → Profiles**  아래에서 프로필을 편집하여  **이미지 캐시**.

### 이미지 빌드 {#building-images}

기본 `docker` 드라이버로 빌드해야 이미지 캐시를 사용할 수 있습니다. 
`docker build`를 직접 실행하거나, `docker/build-push-action`을 
`docker/setup-buildx-action` 없이 사용하거나 `driver: docker` 옵션과 함께 사용하세요.:

```yaml
      - uses: docker/build-push-action@v6
        with:
          context: .
          tags: my-app:latest
```

이미지는 작업의 이미지 스토리에 저장되므로 `load: true`가 필요 없습니다. 
`cache-from: type=gha` 또는 `cache-to: type=gha`를 설정하지 마세요. `docker` 드라이버는 
이를 지원하지 않으며, 이미지 캐시가 이미 레이어를 보관합니다.

`docker/setup-buildx-action`은 기본적으로 `docker-container` 빌더를 생성합니다.
이 빌더는 매 작업마다 새로운 이름의 컨테이너에 캐시를 보관하므로 
매번 비어 있는 상태로 시작되어 이미지 캐시를 사용하지 않습니다. 
`docker` 드라이버에 없는 멀티 플랫폼 빌드 같은 기능이 필요할 때만 사용하고, 
레지스트리나 `gha` 캐시와 함께 사용하세요.

빌드 내부의 의존성 다운로드 및 컴파일러 캐시에는 BuildKit 캐시 
마운트를 사용하세요. 스텝의 입력이 
변경되어도 내용이 빌드 캐시에 유지되므로, 하나의 의존성이 변경되어도 나머지를 다시 다운로드하지 않습니다: 

```dockerfile
# syntax=docker/dockerfile:1
FROM node:22
WORKDIR /app
COPY package.json package-lock.json ./
RUN --mount=type=cache,target=/root/.npm npm ci
COPY . .
RUN npm run build
```

캐시 마운트는 10GB 빌드 캐시 제한에 포함됩니다.

## 이미지 pull {#image-pulls}

Docker Hub pull은 Tuist에서 운영하는 pull-through 캐시를 통해 제공되므로, 작업이 Docker Hub의 익명 속도 제한을 소모하지 않습니다. 다른 레지스트리의 이미지는 직접 pull됩니다.

네이티브 작업이나 컨테이너 작업에서 영구 의존성 디렉터리를 사용하려면 <.localized_link href="/guides/features/runners/cache-volumes">캐시 볼륨 가이드</.localized_link>를 참조하세요..
