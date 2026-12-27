---
{
  "title": "디버깅",
  "titleTemplate": ":title · CLI · Tuist",
  "description": "로그 및 네트워크 기록을 사용하여 Tuist 문제를 디버깅하는 방법을 알아보세요."
}
---
# 디버깅 {#debugging}

Tuist는 명령어가 예상대로 작동하지 않을 때 문제를 진단할 수 있도록 여러 도구를 제공합니다.

> [!WARNING]
> 세션 데이터에는 파일 경로, 프로젝트 이름, 요청/응답 본문과 같은 민감한 정보가 포함될 수 있습니다. 민감한 헤더(예: Authorization)는 마스킹되지만, 다른 사람과 세션 데이터를 공유할 때는 주의해야 합니다.


## 세션 데이터 {#session-data}

명령어 호출이 의도한 결과를 반환하지 않는 경우, 세션 데이터를 검사하여 문제를 진단할 수 있습니다. CLI는 로그를 다음 위치로 전달합니다. [OSLog](https://developer.apple.com/documentation/os/oslog) 및 파일 시스템.

각 실행 시, 다음 위치에 세션 디렉터리를 생성합니다. `$XDG_STATE_HOME/tuist/sessions/{uuid}/` 여기서 `$XDG_STATE_HOME` 값은 `~/.local/state` 환경 변수가 설정되지 않은 경우입니다. 다음을 사용하여 `$TUIST_XDG_STATE_HOME` Tuist 전용 상태 디렉터리를 설정할 수도 있으며, 이는 다음보다 우선합니다. `$XDG_STATE_HOME`.

각 세션 디렉터리에는 다음이 포함됩니다:
- **`logs.txt`** - CLI 세션의 텍스트 로그
- **`network.har`** - [HTTP Archive (HAR)](https://w3c.github.io/web-performance/specs/HAR/Overview.html) 세션 중 발생한 모든 네트워크 요청 및 응답을 포함하는 파일

### HAR 파일 시각화 {#visualizing-har-files}

HAR 파일은 세션 중 발생한 모든 HTTP 요청 및 응답을 기록하므로 서버 통신 문제를 디버깅하는 데 유용합니다. 다음 도구를 사용하여 HAR 파일을 열 수 있습니다:

- **[Proxyman](https://proxyman.io/)**: HTTP 트래픽을 확인하고 분석할 수 있는 네이티브 macOS 앱입니다. 파일 > 가져오기를 통해 HAR 파일을 가져오세요.
- **브라우저 개발자 도구**: Chrome, Firefox, Safari 모두 네트워크 탭에서 HAR 파일 가져오기를 지원합니다.
- **[HAR Viewer](http://www.softwareishard.com/har/viewer/)**: 웹 기반 HAR 파일 뷰어.

> [!TIP]
> Tuist의 디렉터리 구조 및 사용자 정의 디렉터리 구성 방법은 다음에서 자세히 알아보세요. <.localized_link href="/cli/directories">디렉터리 문서</.localized_link>.


> [!TIP]
> **xcodebuild 원시 출력**
>
> 실행 명령어는 `xcodebuild` xcbeautify로 출력을 포맷팅합니다. 다음을 전달하여 `--verbose` 포맷팅되지 않은 출력을 확인할 수 있습니다. 자세한 내용은 다음을 참조하세요. <.localized_link href="/guides/integrations/continuous-integration#xcodebuild-output-formatting">xcodebuild 출력 형식 지정</.localized_link>.

기본적으로 CLI는 실행이 예기치 않게 종료될 때 세션 경로를 출력합니다. 그렇지 않은 경우 위에서 언급한 경로(가장 최근 세션 디렉터리)에서 세션 데이터를 찾을 수 있습니다.

5일 이상 된 세션 디렉터리는 자동으로 정리됩니다. Tuist는 기본적으로 최대 50개의 비활성 세션 디렉터리만 유지하며, 현재 실행 중인 Tuist 프로세스가 소유한 세션은 보존합니다. 동일한 상태 디렉터리에서 많은 Tuist 명령어를 실행하는 CI 환경에서는 다음을 사용하여 비활성 세션 상한을 늘릴 수 있습니다. `TUIST_SESSION_MAX_SESSIONS`, 예를 들어 `TUIST_SESSION_MAX_SESSIONS=200`. 잘못된 값, 0, 음수 값은 무시되며 Tuist는 기본값 50으로 되돌아갑니다.

### 지속적 통합 {#diagnose-issues-using-logs-ci}

환경을 쉽게 폐기할 수 있는 CI에서는 파이프라인을 구성해 Tuist 세션 데이터를 내보내도록 설정할 수 있습니다.
아티팩트 내보내기는 CI 서비스의 일반적인 기능이며, 구성은 사용하는 서비스에 따라 다릅니다.
예를 들어 GitHub Actions에서는 다음을 사용하여 `actions/upload-artifact` 액션으로 세션 데이터를 아티팩트로 업로드할 수 있습니다.

```yaml
name: Node CI

on: [push]

env:
  TUIST_XDG_STATE_HOME: /tmp

jobs:
  build:
    runs-on: ubuntu-latest
    steps:
      - name: Checkout repository
        uses: actions/checkout@v4
      # ... other steps
      - run: tuist generate
      # ... do something with the project
      - name: Export Tuist session data
        if: failure()
        uses: actions/upload-artifact@v4
        with:
          name: tuist-sessions
          path: /tmp/tuist/sessions/
```

### Xcode 캐시 디버깅 {#cache-daemon-debugging}

Xcode 캐시 문제를 디버깅하려면 다음을 `TUIST_CAS_LOG` 파일 경로로 설정하세요. 실행 시 `tuist setup cache` 및 빌드 시 모두 설정합니다. Tuist는 해당 파일에 캐시 통계 및 오류를 추가합니다.

```bash
export TUIST_CAS_LOG=$HOME/.local/state/tuist/cas.log
tuist setup cache
xcodebuild build -scheme YourScheme
```

CI에서 Tuist는 이 로그를 다음 위치에 씁니다. `~/.local/state/tuist/cas.log` 구성 없이도

Xcode 캐시는 양자 내성 키 교환(X25519MLKEM768)을 사용하여 Tuist 캐시에 연결하므로, 첫 번째 TLS 메시지는 약 1.5KB입니다. 네트워크의 방화벽이나 프록시가 해당 메시지를 차단하여 캐시에 연결할 수 없는 경우, 이를 끄고 다음을 실행하세요. `tuist setup cache` 을 다시 실행하세요.

```bash
export TUIST_CAS_CLASSICAL_KEY_EXCHANGE=1
tuist setup cache
```

변수를 설정 해제하고 다음을 실행하여 `tuist setup cache` 을 다시 실행하면 다시 활성화됩니다.

## 네트워크 타임아웃 및 재시도 조정 {#tuning-network-timeouts}

Tuist의 모든 [하이퍼텍스트 전송 프로토콜(HTTP)](https://developer.mozilla.org/en-US/docs/Web/HTTP) 트래픽(서버 호출, 레지스트리, 미리보기, 캐시 아티팩트 전송 포함)은 공유 `URLSession` 합리적인 기본값을 통해 처리됩니다. 느리거나 혼잡한 네트워크 경로(예: 기업 프록시를 통해 오브젝트 스토리지에 연결하는 자체 호스팅 환경)에서는 개별 요청이 기아 상태에 빠져 완료 전에 리소스 시간 초과에 도달할 수 있습니다. 특히 캐시 다운로드의 경우, 시간 초과가 발생하면 Tuist는 모듈을 소스에서 빌드하는 방식으로 폴백하며, 이는 캐시된 바이너리를 기다리는 것보다 훨씬 더 많은 비용이 듭니다. 환경 변수를 통해 기본 설정을 조정할 수 있으며, 설정되지 않았거나 잘못된 값으로 설정된 경우 기본값이 적용됩니다.

```bash
# Maximum time (in seconds) a single resource transfer can take before it's cancelled
# (default: 90, or 600 for whole-file transfers such as test-product shard artifacts)
export TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE=600

# Maximum time (in seconds) to wait for new data on an existing request (default: 120)
export TUIST_HTTP_TIMEOUT_INTERVAL_FOR_REQUEST=300

# Maximum number of simultaneous connections per host (default: 20)
export TUIST_HTTP_MAXIMUM_CONNECTIONS_PER_HOST=40

# Maximum retries after the initial attempt (default: 3, maximum: 10)
export TUIST_HTTP_MAXIMUM_RETRY_COUNT=1

# Initial exponential backoff delay in milliseconds (default: 100, maximum: 30000)
export TUIST_HTTP_RETRY_BASE_DELAY_IN_MILLISECONDS=250
```

리소스 시간 초과는 전체 전송에 대한 실제 시간 제한이지 정지 가드가 아니므로, 이동하는 가장 큰 아티팩트에 충분히 큰 값이어야 합니다. 따라서 샤드가 다운로드하는 테스트 제품과 같은 전체 파일 전송은 90초 대신 10분으로 기본 설정되며, 정지된 전송은 여전히 다음 시간 이후에 실패합니다. `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_REQUEST` 새 데이터가 없으면 실패합니다. 해당 전송은 다음을 읽습니다. `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE` 값을 높이기 위해서만 사용되며, 10분 미만으로 낮추지는 않습니다. 따라서 캐시 요청을 빠르게 실패하도록 선택한 값이 샤드의 테스트 제품 다운로드까지 취소하지는 않습니다. 다음을 높이면 `TUIST_HTTP_TIMEOUT_INTERVAL_FOR_RESOURCE` 시간 초과 대신 복구 가능하지만 느린 다운로드를 완료할 수 있습니다. 캐시 다운로드의 경우 이는 소스 빌드로 폴백하는 대신 캐시 히트를 달성한다는 의미이므로 의도적으로 높여야 합니다. 느린 캐시 다운로드를 유지하는 값은 소스 빌드로의 폴백도 지연시킵니다. 다음을 낮추면 `TUIST_HTTP_MAXIMUM_RETRY_COUNT` 여러 시도에서 최악의 경우 대기 시간이 곱해지는 것을 방지하여 더 긴 시간 초과를 유지할 수 있습니다. 재시도 지연은 실패할 때마다 두 배로 증가하며, 최대 하나의 기본 지연 시간에 무작위 지터를 포함하고 30초를 초과하지 않습니다.

## 사용자 정의 CA 인증서 신뢰 {#trusting-a-custom-ca-certificate}

기본적으로 Tuist는 운영 체제의 루트 저장소를 기준으로 TLS 인증서를 검증합니다. 개인 인증 기관을 사용하는 자체 호스팅 Tuist나 Kura 서버를 실행할 때는 Tuist도 해당 CA를 신뢰해야 합니다. 시스템 키체인에 루트 인증서를 설치하고 SSL용으로 신뢰 설정하는 것이 표준 방법이지만, GUI 세션이나 신뢰 비트를 설정할 모바일 기기 관리(MDM)가 없는 헤드리스 CI 호스트에서는 현실적으로 적용하기 어렵습니다.

이러한 경우 Tuist가 CA 인증서 번들을 직접 가리키도록 할 수 있습니다. 번들은 PEM(하나 이상의 연결된 `-----BEGIN CERTIFICATE-----` 블록) 또는 단일 DER 파일일 수 있습니다. 시스템 루트 저장소는 이와 함께 계속 신뢰되므로, 공개 인증서는 정상적으로 유효성 검사를 계속하며 인증서 평가는 우회되지 않습니다.

```bash
# Path to a PEM/DER CA bundle to trust on top of the system root store (default: unset)
export TUIST_CA_CERTIFICATE=/etc/ssl/certs/self-hosted-ca.pem
```

다음에서 선언할 수도 있습니다. <.localized_link href="/references/tuist-toml">설정 파일</.localized_link>:

```toml
[network]
ca_certificate = "/etc/ssl/certs/self-hosted-ca.pem"
```

다음 `TUIST_CA_CERTIFICATE` 환경 변수는 구성 파일보다 우선하므로, 커밋된 매니페스트를 변경하지 않고도 CI 비밀로 제공하는 데 편리합니다.
