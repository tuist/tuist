---
{
  "title": "Bazel 캐시",
  "titleTemplate": ":title · 캐시 · 기능 · 가이드 · Tuist",
  "description": "Tuist를 사용하여 팀과 CI 간에 Bazel 원격 캐시 항목을 공유하세요."
}
---
# Bazel 캐시 {#bazel-cache}

Tuist는  [Remote Execution API](https://github.com/bazelbuild/remote-apis) 를 원격 캐시로 연결할 수 있는 캐시를 제공합니다. 액션의 출력이 이미 캐시에 있는 경우, Bazel은 해당 액션을 건너뛰고 Tuist의 캐시에서 결과를 가져와 팀과 CI 환경 전체의 컴파일 시간을 절약합니다. GitHub Actions 설정은  [GitHub Actions의 Bazel](https://tuist.dev/solutions/bazel-github-actions)을(를) 참조하세요. 원격 캐싱 작동 방식 및 자체 호스팅 캐시와 관리형 캐시의 비교는  [Bazel 원격 캐시](https://tuist.dev/solutions/bazel-remote-cache).

## 설정 {#setup}

Bazel 워크스페이스 루트에서 다음을 실행하세요.

```bash
tuist bazel setup
```

이 명령은  `.bazelrc.tuist`  파일을  `.bazelrc` 옆에 생성하며, 가장 가까운 Tuist 캐시 리전에 연결되고 워크스페이스별 자격 증명 도우미를 통해 인증됩니다. 또한  `try-import` 줄을 저장소의  `.bazelrc`:

```text
try-import %workspace%/.bazelrc.tuist
```

전달하세요 `--no-add-bazelrc-import` 가져오기를 직접 관리하려면

추가하세요 `.bazelrc.tuist` 를  `.gitignore` 커밋하는 대신 각 머신에서 설정을 실행하세요. 생성된 파일은 현재 사용자의 Tuist 구성 디렉터리에 있는 절대 자격 증명 도우미 경로와 해당 파일을 생성한 머신과 가장 가까운 캐시 리전을 가리키므로, 두 값 모두 팀원이나 CI 러너로 이전되지 않습니다.  `try-import` 줄의 `.bazelrc`줄을 커밋하세요. 이 줄은 모든 머신에서 동일합니다.

설정은 기존  `.bazelrc` 을(를) Bazel 워크스페이스 마커를 찾을 수 없거나, 파일이 심볼릭 링크이거나, 이미 원격 캐시 또는 Build Event Service를 구성한 경우에는 그대로 둡니다. 이렇게 하면 다시 실행해도 멱등성이 유지됩니다.

일반적인 Bazel 명령을 실행하여 통합을 확인하세요.

```bash
bazel build //...
```

그 후 캐시 활동은 프로젝트의  **Bazel 캐시**  페이지에 표시되며, Tuist 대시보드에서 캐시 전송, 다운로드 및 업로드, 읽기 및 쓰기 지연 시간, 처리량, 액션 캐시 히트율을 보여줍니다. 프로젝트  **개요** 에는 빌드 시간과 함께 동일한 액션 캐시 히트율의 요약이 표시됩니다.

단일 명령이 캐시를 어떻게 사용했는지 확인하려면  **호출**. 에서 엽니다. 호출 페이지는 액션 캐시 조회와 콘텐츠 객체 요청을 분리하므로, 콜드 액션 캐시와 느린 아티팩트 다운로드를 구분할 수 있습니다.

## 원격 실행 {#remote-execution}

Tuist는 Linux 실행기에서 Bazel 작업을 실행할 수 있어 캐시 미스가 로컬 머신이나 CI 러너 대신 원격에서 실행됩니다. 모든 계정에서 사용할 수 있으며, setup에 `--remote-execution`을 전달하세요:

```bash
tuist bazel setup --remote-execution
```

그러면 설정은 Bazel을 Tuist의 실행기가 있는  `.bazelrc.tuist`, 원격 캐시 옆에 위치합니다. 실행될 때마다 현재 executor와 이미지를 조회하므로 생성된 값을 복사하지 말고 setup을 다시 실행하세요. 액션은 로컬 머신에 설치된 도구가 아닌 executor의 Linux 툴체인으로 실행되므로, 워크스페이스에 필요한 툴체인을 선언해야 합니다.

Setup은 또한 `--jobs` 을 계정이 동시에 실행할 수 있는 원격 액션 수의 두 배로 설정하여, 각 액션이 다음 액션을 대기하도록 합니다. 이 설정이 없으면 Bazel은 머신의 코어 수만큼 액션을 병렬로 실행하며, 2코어 CI runner는 두 개의 원격 액션만 동시에 실행합니다.

다른 값을 사용하려면 `--jobs` 를 명령줄에서 전달하거나 `.bazelrc` 다음 뒤에 `try-import` 줄에 추가합니다. Bazel은 마지막으로 읽은 값을 사용하므로 `--jobs` 해당 줄보다 앞에 있는 값은 생성된 값으로 대체됩니다.

### 툴체인 {#remote-execution-toolchains}

원격 액션은 Ubuntu 24.04, `/usr/bin`의 GCC 및 Clang, CMake, Python 3이 설치된 Linux x86_64 실행기에서 실행됩니다. JDK나 Rust 툴체인은 없습니다. 액션은 공개 HTTPS에 접근할 수 있습니다. 액션이 실행하는 모든 도구가 실행기에 동일한 경로로 존재하거나 Bazel 자체에서 제공될 때 빌드가 원격으로 작동합니다. Bazel이 다운로드하는 툴체인(헤르메틱 툴체인)이 신뢰할 수 있는 선택입니다. 실행기나 로컬 머신의 설치 상태에 의존하지 않으므로 노트북, CI, Tuist 실행기 모두에서 동일한 빌드 결과를 제공하며, 캐시 항목도 이 세 환경 간에 공유됩니다.

가장 흔한 실패 원인은 Bazel을 실행하는 머신에서 감지된 툴체인입니다. 이때 Bazel은 `/Library/Java/...`과 같은 경로를 가리키는 명령을 전송합니다., `/opt/homebrew/...` 또는 `~/.cargo/bin/rustc`이며, 액션은 원격에서 "No such file or directory" 오류와 함께 실패합니다. **로그** 및  **명령** Linux에서 Bazel 실행 또는 실행 플랫폼 선언

#### Bazel은 실행 플랫폼을 위한 툴체인을 선택하며, 기본적으로 이는 Bazel을 실행하는 머신입니다. Tuist Linux runner와 같은 Linux x86_64 머신에서는 이미 실행기와 일치합니다. macOS 또는 arm64 머신에서는 Linux x86_64 플랫폼을 선언하고 등록해야 합니다. {#remote-execution-platform}

Bazel은 실행 플랫폼을 위한 툴체인을 선택하며, 기본적으로 이는 Bazel을 실행하는 머신입니다. Tuist Linux 러너와 같은 Linux x86_64 머신에서는 이미 실행기와 일치합니다. macOS 또는 arm64 머신에서는 Linux x86_64 플랫폼을 선언하고 등록하세요.

```starlark
# BUILD.bazel at the workspace root
platform(
    name = "tuist_linux_x86_64",
    constraint_values = [
        "@platforms//os:linux",
        "@platforms//cpu:x86_64",
    ],
)
```

```bash
# .bazelrc
build --extra_execution_platforms=//:tuist_linux_x86_64
```

이 플랫폼에서는 `exec_properties`을 설정하지 마세요. 설정은 이미지 등 실행기의 속성을 `--remote_default_exec_properties`과 함께 전달하며, Bazel은 이를 아무것도 설정하지 않은 플랫폼에만 사용합니다.

#### C 및 C++ {#remote-execution-cc}

Bazel의 자동 구성된 C++ 툴체인은 Bazel을 실행하는 머신에서 찾은 컴파일러를 사용합니다. `/usr/bin`에 GCC가 있는 Linux x86_64 머신에서도 원격으로 작동하지만, 로컬과 원격의 컴파일러 버전이 다르면 다른 결과가 나오므로 캐시 히트가 줄어듭니다. 헤르메틱 LLVM 툴체인은 이 두 가지를 모두 해결합니다.

```starlark
# MODULE.bazel
bazel_dep(name = "toolchains_llvm", version = "1.14.0")

llvm = use_extension("@toolchains_llvm//toolchain/extensions:llvm.bzl", "llvm")
llvm.toolchain(llvm_version = "19.1.7")
use_repo(llvm, "llvm_toolchain")

register_toolchains("@llvm_toolchain//:all")
```

#### Rust {#remote-execution-rust}

실행기에는 `rustc`이 없습니다.. `rules_rust`은 등록하는 각 실행 플랫폼에 대해 Rust 툴체인을 다운로드하므로, 버전을 고정하고 해당 툴체인을 등록하세요.

```starlark
# MODULE.bazel
bazel_dep(name = "rules_rust", version = "0.76.1")

rust = use_extension("@rules_rust//rust:extensions.bzl", "rust")
rust.toolchain(
    edition = "2021",
    versions = ["1.90.0"],
)
use_repo(rust, "rust_toolchains")

register_toolchains("@rust_toolchains//:all")
```

Java 및 Kotlin [Executor 크기](#executor-sizes).

#### Java 및 Kotlin {#remote-execution-java}

실행기에는 JDK가 없습니다. 기본적으로 Bazel은 Bazel을 실행하는 머신에 설치된 JDK(`local_jdk`)를 사용하여 Java를 컴파일하고 실행하지만, 이는 원격에 존재하지 않습니다. 대신 Bazel이 다운로드하는 JDK 중 하나를 사용하세요.

```bash
# .bazelrc
build --java_language_version=21
build --java_runtime_version=remotejdk_21
build --tool_java_language_version=21
build --tool_java_runtime_version=remotejdk_21
```

#### 전체 적용 전 빌드 확인 {#remote-execution-check}

원격 실행으로 전체 빌드를 한 번 실행한 다음 동일한 빌드를 다시 실행하세요. 첫 번째 빌드는 모든 액션이 원격으로 실행될 수 있는지 보여주며, 실패한 액션의 페이지에는 명령어와 누락된 경로가 표시됩니다. 두 번째 빌드는 거의 전적으로 캐시 히트여야 합니다. 두 번째 빌드에서 미스가 많다면 Bazel을 실행하는 머신에서 찾은 도구나 `--action_env`을 통해 전달된 환경 변수와 같이 빌드 간 액션의 입력이나 환경이 변경되는 것이 있다는 의미입니다..

### 한도 및 청구 {#limits-and-billing}

계정의 한도는 원격 작업이 동시에 확보할 수 있는 vCPU와 메모리량을 제한합니다:

| 요금제 | vCPU | 메모리 |
| --- | --- | --- |
| Air | 8 | 16 GB |
| Pro 및 Enterprise | 초기 16개, 최대 64개까지 증가 | 초기 32GB, 최대 128GB까지 증가 |

Pro 및 Enterprise 요금제에서는 작업이 몇 초 이상 대기할 경우 한도가 자동으로 증가합니다. 이는 팀 규모가 커질 때 별도로 요청할 필요가 없도록 시간당 최대 한 번 적용됩니다. 만약 빌드가 64 vCPU에서 계속 대기한다면, [문의해 주세요](mailto:contact@tuist.dev) 계정 핸들과 빌드가 동시에 실행하는 작업 수를 알려주세요.

원격 실행 시간은 Linux 러너 시간과 마찬가지로 실행기 크기에 따라 청구되며, 동일한 무료 월간 사용량을 공유합니다. Air 계정이 무료 사용량을 모두 소진하면 다음 달로 초기화되거나 요금제를 업그레이드할 때까지 원격 작업이 실패합니다. 그사이 로컬에서 빌드하려면 `--remote-execution` 없이 setup을 실행하세요.

### Executor 크기 {#executor-sizes}

액션은 기본적으로 4GB의 메모리와 2개의 vCPU를 사용합니다. `tuist-memory-gb` execution 속성을 설정하여 더 작거나 큰 VM을 요청할 수 있습니다.

| `tuist-memory-gb` | 메모리 | vCPU | 워크스페이스 디스크 |
| --- | --- | --- | --- |
| `2` | 2 GB | 1 | 30 GB |
| `4` (기본값) | 4 GB | 2 | 30 GB |
| `8` | 8 GB | 4 | 30 GB |
| `16` | 16 GB | 8 | 30 GB |

예를 들어, **다음 뒤에** 해당 `try-import` 줄의 `.bazelrc` 기본적으로 8GB를 요청합니다:

```text
build --remote_default_exec_properties=tuist-memory-gb=8
```

특정 타겟에 대해서는 `exec_properties = {"tuist-memory-gb": "8"}` 대신 Bazel 규칙에 사용합니다. `2`, `4`, `8` 및  `16` 만 지원됩니다. `2` 동일한 제한 내에서 동시에 두 배 더 많은 액션을 실행하지만, 대규모 컴파일러 및 링커 단계는 메모리가 부족할 수 있습니다. 해당 타겟을 `4` 이상으로 되돌리세요. 더 큰 액션은 계정에 할당된 vCPU 및 메모리 제한을 비례적으로 더 많이 소모하여 동시에 실행할 수 있는 수를 줄입니다. shape은 두 제한을 모두 충족해야 합니다. 생성된 `--jobs` 은 기본 shape을 사용하므로, 더 큰 shape을 요청할 때 필요에 따라 재정의하세요.

실행기는 현재 Tuist의 Linux amd64 이미지를 사용합니다. 임의의 컨테이너 이미지, 기타 실행 운영체제 및 아키텍처, 영구 액션 워커, 자체 실행기는 setup을 통해 구성할 수 없습니다. 현재 이미지와 엔드포인트를 확인하려면 setup을 다시 실행하세요. 실행기의 빌드 환경이 변경되면 원격 액션이 실패하고 `tuist bazel setup --remote-execution`을 다시 실행하라는 메시지가 표시됩니다. 각 작업에서 setup을 실행하는 CI는 새 이미지를 자동으로 적용합니다.

### 실행 중인 작업 및 사용량 {#running-actions-and-usage}

프로젝트의 **원격 실행** 페이지에는 현재 실행 중인 작업과 완료된 작업이 표시됩니다.

- **호출** 목록에는 먼저 실행 중인 Bazel invocations이 표시되며, 5초마다 새로 고쳐져 각 작업의 실행 시간과 원격 작업 중 실행 중이거나 대기 중인 작업의 수가 표시됩니다. Kura가 타겟 패턴을 수신하면 invocation이 나타나고 완료 보고서가 도착할 때까지 유지됩니다. 하나를 열면 해당 **Executions**: 먼저 VM에서 실행 중이거나 VM을 기다리는 원격 작업이 표시되고, 그다음 가장 최근에 완료된 50개의 작업과 그 결과(Passed, Cached, Failed 또는 Error)가 표시됩니다. 각 작업에는 mnemonic, 타겟, 머신 크기 및 현재까지의 소요 시간이 포함됩니다. 방금 완료된 작업은 최대 1분 동안 **완료 중** 으로 표시되며, 레코드가 도착할 때까지 최대 1분간 유지됩니다. 모든 행을 클릭하면 작업 페이지가 열립니다. 작업이 실행 중인 동안에는 페이지에 상태, 머신 및 digest가 표시되며, 완료되면 전체 레코드가 로드됩니다. 실행 게이트웨이가 미리 준비한 VM에서 실행하는 작업은 실행 중에는 목록에 표시되지 않으며, 완료된 작업 중에 나타납니다. 목록을 검색하거나 필터링하는 동안에는 실행 중인 invocations이 표시되지 않습니다.
- **Analytics** 에는 먼저 **Executions** 및  **총 실행 시간** 이 표시되며, 이전 기간 대비 변화량과 시간에 따른 차트가 제공됩니다. 총 실행 시간은 각 작업의 executor가 VM에서 실행된 시간으로, 입력 가져오기 및 출력 업로드가 포함되지만 대기열 또는 VM 준비 시간은 제외됩니다. 이 시간은 **Usage** 페이지에서 청구되는 시간입니다. 캐시에서 제공된 결과는 실행으로 간주되지 않습니다.

동일한 데이터는 다음에서도 확인할 수 있습니다. `GET /api/projects/{account_handle}/{project_handle}/remote-execution/activity` 및  `GET /api/projects/{account_handle}/{project_handle}/remote-execution/usage` (선택 사항인 `from` 및  `to`, 기본값은 최근 30일이며 최대 366일까지 포함), 그리고 `get_remote_execution_activity` 및  `get_remote_execution_usage` MCP 도구.

### 원격 작업 타이밍 {#remote-action-timings}

나머지 **Analytics**  및  **호출** 표에는 기록된 원격 단계가 있는 작업이 포함됩니다. 이전 기간 대비 변화량과 함께 평균 및 p50/p90/p99 대기열 및 실행 시간, 추세 차트, 각 invocation의 단계 타이밍에 대한 링크가 제공됩니다. 날짜별 필터링(최대 90일)이 가능합니다. invocations 표에는 각 invocation의 평균, p50 및 p90 실행 시간이 표시됩니다. 명령, 타겟 또는 invocation ID로 검색하고, 상태, 명령, 타겟 또는 원격 작업 수로 필터링할 수 있으며, Invocation을 제외한 모든 열로 정렬할 수 있습니다. 검색 및 표 필터는 analytics가 아닌 invocations 표에만 적용됩니다.

invocation의 **원격 실행** 탭을 열면 **Executions**, 이 표시되며, 원격 작업이 소요 시간(긴 것부터) 또는 시작 시간순으로 정렬됩니다. 각 원격 작업당 한 행씩 표시되며, 프로필 대비 시작 시점, 소요 시간, 그리고 대기열, 입력 가져오기, 실행 및 출력 업로드 시간으로 분할된 막대가 페이지에서 가장 긴 작업에 맞춰 조정되어 표시됩니다. 막대에 마우스를 올리면 각 단계의 소요 시간이 표시됩니다. 이 표는 업로드된 Bazel 프로필을 사용하며, 서버 단계를 동일한 프로필 스레드의 명확한 작업에만 연결합니다.

누락된 타이밍은 **기록되지 않음**, 을 의미하며 0을 의미하지 않습니다. 이전 프로필, 누락된 작업 간격 및 Bazel에서 생략된 짧은 단계로 인해 원격 작업이 발생했더라도 표가 비어 있을 수 있습니다. 기록된 재시도는 각 작업 내에서 합산됩니다. 서버 메타데이터는 캐시된 결과를 설명할 수 있으므로, 이러한 타이밍은 새로운 실행의 증거나 청구 가능한 사용량이 아닙니다. 클라이언트 입력 업로드 및 로컬에서 실행된 출력의 업로드는 출력 업로드 시간에서 제외됩니다.

동일한 데이터는 다음을 포함한 빌드 단계 REST 엔드포인트에서도 확인할 수 있습니다. `remote_execution=true`  및  `list_bazel_build_steps` / `get_bazel_build_step` MCP 도구. 타이밍은 프로파일 단계와 함께 90일 동안 보관됩니다.

### 원격 작업 검사 {#inspect-a-remote-action}

Tuist의 실행기가 작업을 기록하면, 호출의  **원격 실행** 탭에서 작업 페이지로 연결됩니다. **개요** 상태 및 종료 코드, 대기열, 입력 가져오기, 실행 및 출력 업로드 시간, 작업이 예약되었는지 또는 호출을 위해 할당된 워커에서 실행되었는지 여부, 워커, 메모리, 타임아웃 및 작업 다이제스트를 표시합니다. 실패한 작업에는 또한  **오류** 카드가 표시됩니다. 이 카드에는 파일별로 그룹화된 표준 오류에서 인식된 컴파일러 오류(Clang, GCC, Swift, javac, Go 및 rustc 형식)가 표시되거나, 인식된 오류가 없는 경우 종료 코드와 표준 오류의 끝 부분이 표시됩니다. **로그** 로그에는 줄 번호와 함께 표준 출력이 표시되고 그 뒤에 표준 오류가 표시되며, 오류 줄이 강조 표시됩니다. CI 작업 로그와 마찬가지로 끝부분에서 열리며,  **이전 줄 불러오기** 페이지를 뒤로 넘깁니다. 레코드는 각 스트림의 첫 16KiB를 보관하며, 실행기는 더 긴 스트림 전체를 실행 아티팩트로 저장하므로 로그와  **오류** 카드가 모든 출력을 커버합니다. 16MiB를 초과하는 스트림은 첫 16KiB와 마지막 16MiB만 보관합니다. 로그의 마커는 바이트가 누락된 위치와 그 이유(매우 긴 스트림에서 건너뛰었거나, 사본이 만료되어 저장되지 않았음 등)를 보여줍니다.  **명령** 카드의  **개요** 에는 명령줄이 표시되며,  **복사** 버튼으로 복사할 수 있습니다. 또한 작업 디렉터리 및 출력 경로, 그리고 접힌 섹션의 환경 및 플랫폼 속성이 표시됩니다.

이름에  `TOKEN`, `SECRET`, `PASSWORD`  또는  `KEY`이 포함된 환경 변수와 해당 이름의 플래그 값은 다음과 같이 표시됩니다:  `****`레코드는 최선의 노력을 다해 생성됩니다. 링크가 없는 행은 작업이 로컬에서 실행되었다는 의미가 아니라, 출력을 명확히 일치시키는 레코드가 없다는 것을 의미합니다. 레코드는 90일 동안 보관됩니다. REST 엔드포인트  `GET /api/projects/{account_handle}/{project_handle}/bazel/invocations/{invocation_id}/remote-actions` 및  `.../remote-actions/{operation_id}`  및  `list_bazel_remote_actions` / `get_bazel_remote_action` MCP 도구는 동일한 레코드를 반환하며,  `.../remote-actions/{operation_id}/logs/{stdout|stderr}` 및  `get_bazel_remote_action_log` 바이트 범위별로 로그를 읽습니다. 저장된 로그 사본은 실행 아티팩트이며 플랜의 실행 아티팩트 기간에 따라 만료됩니다.

## 빌드 인사이트 {#build-insights}

기본적으로,  `tuist bazel setup` Bazel의 Build Event Service도 구성하여 완료된 명령이  **호출** 대시보드에 표시되도록 합니다.  <.localized_link href="/guides/features/build-insights/bazel">Bazel 빌드 인사이트</.localized_link> 에서 대시보드에 표시되는 내용과 사용자 정의 메타데이터를 첨부하는 방법을 확인하세요.

원격 캐시만 사용하고 빌드 이벤트 스트림을 전송하지 않으려면 다음을 사용하여 옵트아웃하세요:

```bash
tuist bazel setup --no-build-insights
```

## 지속적 통합 {#continuous-integration}

다음 문서의 방법 중 하나로 CI를 인증 <.localized_link href="/guides/server/authentication#continuous-integration">인증 가이드</.localized_link>, 그다음  `tuist bazel setup` 체크아웃 단계에서 한 번 실행해  `.bazelrc.tuist` 러너의 올바른 리전이 반영되도록 합니다. 자세한 내용은  <.localized_link href="/guides/integrations/continuous-integration">지속적 통합 가이드</.localized_link> 에서 제공업체별 예시를 확인하세요.

## 데이터 보존 {#data-retention}

Tuist는 원격 캐시 관찰 데이터를 90일 동안 보관합니다. 전체 정책은  <.localized_link href="/guides/server/data-retention">데이터 보존</.localized_link> 문서를 참조하세요.
