---
{
  "title": "커스텀 이미지",
  "titleTemplate": ":title · 러너 · 기능 · 가이드 · Tuist",
  "description": "자체 이미지에서 Linux 러너 작업, 샌드박스 및 에이전트 세션을 실행하세요. 공개 OCI 이미지나 Dockerfile을 등록하고 빌드한 후 프로필 및 에이전트 환경에서 선택하면 됩니다."
}
---
# 커스텀 이미지 {#custom-images}

커스텀 이미지는 <.localized_link href="/guides/features/runners/images">Tuist Linux 이미지</.localized_link>를 여러분만의 이미지로 대체하므로, 매번 실행할 때마다 툴체인을 설치할 필요 없이 이미 설치된 상태로 작업과 에이전트 세션을 시작할 수 있습니다. 하나의 이미지로 다음 세 곳을 지원합니다.

- **Linux 러너 프로필.** 해당 프로필이 실행하는 모든 작업은 이 이미지를 부팅합니다.
- **Linux 샌드박스.** 샌드박스에서 기본 템플릿 대신 이 이미지를 부팅할 수 있습니다.
- **Linux 에이전트 환경.** Claude, Claude Code 또는 Gemini 환경의 새 세션은 이 이미지를 부팅합니다.

> [!NOTE]
> 커스텀 이미지는 얼리 액세스 기능입니다. [문의하기](mailto:contact@tuist.dev) 계정에서 이 기능을 활성화하려면 문의해 주세요. 관리하려면 계정 관리자 권한이 필요합니다.

## 이미지 등록 {#register}

이미지는 다음 두 가지 출처 중 하나에서 가져옵니다.

- **공개 OCI 이미지** `docker.io` 또는 `ghcr.io`에서 태그 또는 SHA-256 다이제스트로 지정합니다. 예를 들어 `ghcr.io/acme/ci:2026-12`와 같습니다. 자격 증명 없이 pull할 수 있어야 하며 `linux/amd64`용으로 빌드되어야 합니다. Tuist는 등록 시 레지스트리가 제공하는 다이제스트로 태그를 해결하므로, 태그가 변경되어도 이미지가 변경되지 않습니다.
- **Dockerfile** 최대 64 KiB 크기까지 지원합니다. Tuist는 격리된 가상 머신에서 이를 빌드하고 결과를 자체 레지스트리에 보관합니다. 빌드 컨텍스트가 없으므로 `COPY` 및 `ADD`는 로컬 파일을 읽을 수 없습니다. 대신 `RUN`을 통해 필요한 파일을 가져오세요.

### 요구 사항 {#requirements}

어떤 방식을 사용하든, 완성된 이미지에는 Tuist가 작업과 세션을 실행하는 데 필요한 요소가 포함되어야 합니다.

- `bash`, `git`, `tar`, `sudo`, `runuser`, `umount`, `mkfs.ext4` 및 `resize2fs`
- ID가 1000인 사용자 및 그룹
- 배포판에 포함된 대로 `/etc/sudoers.d`을(를) 포함하는 `/etc/sudoers`

최소 기본 이미지에는 이러한 기능 중 일부가 없습니다. 기본 `ubuntu:24.04` 이미지에는 사용자가 있지만 도구는 없으므로, 다음 Dockerfile로 시작하는 것이 좋습니다:

```dockerfile
FROM docker.io/library/ubuntu:24.04
RUN apt-get update && apt-get install -y git sudo e2fsprogs
```

사용자 1000이 없는 기본 이미지에서는 `RUN useradd --create-home --uid 1000 user`을(를) 사용하여 추가합니다. 누락된 항목이 있으면 빌드가 실패하며 해당 항목을 표시합니다.

다음 위치에서 등록하세요: **이미지** 계정 대시보드의 이미지 페이지에서 등록하거나 CLI를 사용할 수 있습니다.

```bash
tuist runner image register android-tools --source ghcr.io/acme/ci:2026-12
tuist runner image register web-tools --dockerfile ./Dockerfile
```

등록한다고 해서 바로 pull이나 빌드가 이루어지지는 않습니다. 하나의 계정에는 최대 20개의 이미지를 등록할 수 있습니다.

## 빌드하기 {#build}

빌드를 통해 이미지는 러너와 샌드박스가 부팅하는 디스크로 변환됩니다. Dockerfile의 경우, Tuist는 이전 빌드에서 계정의 빌드 캐시를 재사용하여 먼저 Dockerfile을 빌드합니다. 그런 다음 코드를 실행하지 않고 이미지를 변환합니다.

```bash
tuist runner image build <image-id>
```

빌드는 보통 몇 분 정도 소요됩니다. 이미지의 **빌드** 탭에는 상태와 소요 시간이 포함된 최신 빌드 목록이 표시되며, 각 빌드의 **로그** 탭에서는 실행 중 Dockerfile 빌드의 출력이 스트리밍되고 종료 후에도 유지됩니다. CLI에서는 다음과 같이 실행합니다.

```bash
tuist runner image builds <image-id>
tuist runner image logs <image-id>   # the latest build
tuist runner image logs <image-id> --build <build-id>
```

Dockerfile 실패, 소스를 익명으로 pull할 수 없음, 이미지에 <.localized_link href="/guides/features/runners/custom-images#requirements">요구 사항</.localized_link>의 항목 누락, 또는 8 GiB 초과 시 빌드가 실패합니다. 빌드 개요에 실패 원인이 표시됩니다.

## 사용하기 {#use}

다음 위치에서 변환된 이미지를 선택할 수 있습니다.

- **Linux 러너 프로필에서**, 프로필의 **이미지** 필드 또는 `tuist runner profile update <profile> --image <image-id>` 명령어로 설정합니다. 해당 프로필을 타겟으로 하는 작업은 이 이미지를 부팅합니다. `--clear-image`를 사용하면 프로필이 Tuist 기본 이미지로 복원됩니다.
- **Linux 에이전트 환경에서**, Claude 또는 Gemini 통합 페이지의 해당 행 또는 `tuist sandbox environment update <environment-id> --image <image-id>` 명령어로 설정합니다. 새 세션은 이 이미지를 부팅하지만, 이미 샌드박스가 있는 세션은 기존 샌드박스를 유지합니다. `--clear-image`를 사용하면 환경이 기본 템플릿으로 복원됩니다. `tuist sandbox environment list`를 통해 각 환경이 부팅하는 이미지를 확인할 수 있습니다.

이미지의 **개요** 탭은 시간이 지남에 따라 이 이미지로 시작된 러너 작업과 샌드박스의 수, 그리고 이를 사용하는 프로필과 환경의 수를 보여줍니다.

## 업데이트하기 {#update}

이미지를 변경하려면 새 이미지를 등록하는 대신 기존 이미지를 업데이트하세요. 프로필과 환경은 이름과 ID를 통해 계속 해당 이미지를 참조합니다.

```bash
tuist runner image update <image-id> --source ghcr.io/acme/ci:2026-12
tuist runner image update <image-id> --dockerfile ./Dockerfile
tuist runner image update <image-id>   # re-resolve the tag or rebuild
```

업데이트가 빌드되는 동안에도 이미지는 현재 버전을 계속 실행합니다. 업데이트가 변환되면 새 작업과 세션에서 이를 사용합니다. 업데이트에 실패하면 아무것도 변경되지 않습니다. **버전** 탭 또는 `tuist runner image versions <image-id>` 명령어는 이미지가 실행한 모든 버전의 목록을 보여주고 현재 버전을 표시합니다.

예를 들어 첫 번째 빌드가 실패하여 변환되지 않은 이미지는 새 소스를 제자리에서 가져옵니다. 대시보드에서  **수정** 버튼을 눌러 Dockerfile을 변경하고 다시 빌드하세요.

## 삭제하기 {#delete}

Tuist는 빌드 중이거나 러너 프로필 또는 에이전트 환경에서 사용하는 이미지를 삭제하려고 하면 거부하며, 해당 이미지를 사용하는 대상을 명시합니다. 먼저 해당 환경에서 이미지를 제거한 후 대시보드나 `tuist runner image delete <image-id>`을(를) 사용하여 삭제하세요. Tuist는 Dockerfile에서 빌드한 이미지를 몇 시간 내에 레지스트리에서 삭제합니다.

## API 및 MCP {#api-and-mcp}

위의 모든 기능은  [Tuist API](https://tuist.dev/api/docs) `/api/accounts/{account_handle}/images` 엔드포인트와 <.localized_link href="/guides/features/agentic-coding/mcp">Tuist MCP 서버</.localized_link>의 계정 이미지 도구를 통해 사용할 수 있습니다. 이미지의 `used_by` 필드는 이를 선택한 프로필과 환경의 목록을 보여줍니다. API를 통해 프로필이나 에이전트 환경에서 이미지를 제거하려면 빈 `account_image_id`를 전송하세요..
