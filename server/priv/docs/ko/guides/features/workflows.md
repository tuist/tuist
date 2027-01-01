---
{
  "title": "워크플로",
  "titleTemplate": ":title · 기능 · 가이드 · Tuist",
  "description": "모든 풀 리퀘스트를 테스트하고 모든 푸시를 배포하세요. Struo로 작성하고 Tuist의 러너에서 실행합니다."
}
---
# 워크플로 {#workflows}

워크플로는 코드가 변경될 때마다 테스트, 빌드, 배포합니다.  [Struo](https://struo.run?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-workflows) 로 작성하고, 저장소 루트의 `struo.star`에서 `trigger`로 실행할 대상을 선언합니다. 누군가 푸시하거나 풀 리퀘스트를 열면, Tuist는 일치하는 트리거 이름의 대상을 각각 자체 <.localized_link href="/guides/features/runners">Tuist Runner</.localized_link>에서 실행하고 결과를 GitHub 체크로 보고합니다.

> [!NOTE]
> 워크플로는 얼리 액세스 중입니다. 계정에서 사용 설정하려면 문의해 주세요.

## 요구 사항 {#requirements}

- 조직에 설치되어 저장소에 접근할 수 있는 Tuist의 GitHub 앱
- 모든 실행이 계획되는 Linux 러너 프로필을 갖춘 <.localized_link href="/guides/features/runners">Tuist Runners</.localized_link>와, 대상에 필요한 경우 macOS 프로필
- `push` 및 `pull_request` 이벤트를 수신하고 저장소 내용을 읽을 수 있는 GitHub 앱. <.localized_link href="/guides/integrations/gitforge/github#github-app-workflows">워크플로용 앱 권한</.localized_link>을 참조하세요..

## 빠른 시작 {#quick-start}

루트 `struo.star`에 대상과 이를 실행할 트리거를 선언합니다.:

```python
LINUX = {"os": "linux", "arch": "x86_64", "tokens": []}

genrule(
    name = "checks",
    srcs = ["checks.sh"] + glob(["lib/**", "test/**"]),
    outs = ["checks.log"],
    cmd_bash = "bash $(location checks.sh) && touch $@",
)

trigger(
    id = "pull-requests",
    on = {"event": "vcs.change_proposed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "checks", "verb": "build", "configuration": LINUX}],
)
```

기본 브랜치에 병합합니다. 다음 풀 리퀘스트는 `checks`를 실행합니다. 별도로 켤 필요가 없습니다. `struo.star`가 실행할 대상을 결정하며, 트리거가 없는 커밋은 아무것도 실행하지 않습니다.

워크플로는 조직에 속합니다. GitHub 앱이 접근할 수 있는 모든 저장소는 Tuist 프로젝트 유무와 관계없이 워크플로를 가질 수 있습니다. 모든 실행은 조직의 **워크플로** 페이지에 표시됩니다.

## 이벤트 {#events}

| 이벤트 | 시작 조건 | `refs`이(가) 일치하는 조건 |
| --- | --- | --- |
| `vcs.change_proposed` | 풀 리퀘스트가 열리거나, 다시 열리거나, 새 커밋이 추가되거나, 다른 기본 브랜치가 지정될 때 | 병합될 대상 브랜치 |
| `vcs.ref_changed` | 브랜치나 태그가 푸시될 때 | 브랜치 또는 태그 |
| `manual` | API 또는 MCP 서버 호출 시 | 실행할 ref, 지정하지 않으면 기본 브랜치 |
| `schedule` | `schedule` 이벤트와 함께 동일한 값 | 동일한 값 |

Tuist에는 아직 자체 스케줄러가 없으므로, `schedule` 트리거는 적절한 시간에 API를 호출할 외부 도구가 필요합니다.

## 머신 {#machines}

이벤트가 하나의 실행을 시작합니다. Tuist는 `invoke`의 각 항목을 자체 전용 새 러너에서 실행하므로, 한 번의 실행에서 Linux와 macOS를 동시에 빌드할 수 있습니다. 항목들은 함께 시작되며 서로를 기다릴 수 없습니다. 모든 항목이 통과해야 실행이 성공합니다. 각 항목은 최대 60분까지 소요될 수 있습니다.

`"affected": True`과 동사 `test`이(가) 포함된 항목은 변경 사항이 영향을 미치는 테스트만 실행합니다. Tuist가 변경 사항을 파악할 수 없는 경우(예: 새 브랜치), 모든 테스트를 실행합니다.

러너는 항목의 `configuration`이(가) 지정하는 Linux `x86_64` 또는 macOS `aarch64`입니다.

## 실시간 실행 추적 {#graph}

실행 페이지는 이벤트가 시작한 모든 타겟을 하나의 타겟 그래프로 그리며, 시작, 캐시 히트, 통과 또는 실패에 따라 채워나갑니다. 트리거가 요청한 타겟은 머신을 기다리는 동안에도 처음부터 표시됩니다. 먼저 실행되는 것은 왼쪽에, 요청한 타겟은 오른쪽에 있습니다. 타겟을 가리키면 해당 타겟이 기다리는 것과 그것을 기다리는 것을 확인할 수 있습니다.

동일한 의존성이 필요한 항목은 그래프에서 이를 공유하며, 이를 빌드한 머신도 표시됩니다. Linux와 macOS 모두에서 빌드된 타겟은 각 시스템 이름과 함께 한 번씩 그려집니다.

실제 빌드의 대부분 타겟은 패키지 관리자가 가져오는 의존성입니다. 타겟이 40개를 초과하면, 그래프는 각 타겟이 생성한 항목(예: Cargo의 모든 크레이트)을 진행 상황과 실패 여부를 보여주는 하나의 그룹으로 그립니다. 자체 타겟이 여전히 너무 많다면, 요청한 타겟에서 가장 멀리 있는 것들을 폴더별로 그룹화합니다.

전환 **타임라인** 각 타겟이 언제 실행되었는지, 무엇이 동시에 실행되었는지, 그리고 무엇이 실행을 지연시켰는지 확인할 수 있습니다.

### 로그 {#logs}

그래프, 타임라인 또는 표에서 타겟을 선택하여 실행 중 실시간으로 출력된 내용을 확인할 수 있습니다. 실행에 실패하면 오류가 발생한 타겟이 열립니다. 그래프에서 타겟이 그룹의 일부로만 표시되는 경우, 이름 아래 경로가 요청한 타겟에서 해당 타겟으로 이어집니다. 20줄이 넘는 로그에는 일치하는 줄을 보여주는 검색 기능이 있습니다.

Tuist는 각 타겟에 대해 최대 16 MiB, 90일 동안 로그를 보관합니다. **전체 로그**, 타겟 이름 옆에 있으며, `prepare` 스크립트의 출력 등 해당 머신이 인쇄한 모든 내용이 포함됩니다. Struo는 타겟이 선언한 시크릿을 마스킹하며, Tuist는 자체 토큰과 작업에 제공한 시크릿을 마스킹합니다. 타겟이 출력하는 다른 모든 내용은 저장되므로 자격 증명을 출력하지 마세요.

조직의 멤버만 로그를 읽을 수 있습니다. 조직이 공개 상태인 경우, Tuist에 로그인한 모든 사용자가 각 실행 시작 시 GitHub에서 공개로 식별한 저장소의 실행 및 타겟을 볼 수 있습니다. 저장소 가시성 변경은 향후 실행에만 영향을 미칩니다. 가시성 기록이 없는 실행은 비공개로 유지됩니다.

### 모든 타겟 {#targets}

그래프 아래 표에는 실패한 대상과 먼저 실행된 대상을 포함하여 모든 타겟이 나열됩니다. 검색하거나 상태로 필터링하고, 타겟을 선택하여 로그를 엽니다. 큰 그래프는 일부 타겟을 그룹으로 표시합니다. 그룹을 선택하면 해당 타겟만 나열됩니다. 페이지 주소에 선택 사항이 유지되므로 공유할 수 있습니다.

그래프를 사용하려면 저장소가 [Tuist 프로젝트에 연결되어](#cache) 있어야 합니다. Struo가 해당 위치에서 진행 상황을 보고하기 때문입니다. 연결되지 않은 경우 그래프에는 트리거가 요청한 타겟만 표시되며, 해당 출력은 전체 로그에 포함됩니다.

## 러너 준비 {#prepare}

Struo는 자동으로 설치됩니다. 타겟에 필요한 다른 도구를 설치하는 스크립트를 저장소의 `tuist.toml`에 지정하세요.:

```toml
[workflows.linux]
    prepare = "scripts/prepare"
    profile = "linux-large"

[workflows.macos]
    prepare = "scripts/prepare-macos"
```

`prepare`는 저장소 루트를 기준으로 타겟 전에 실행되는 실행 가능한 스크립트입니다. `profile`은 러너 프로필의 이름을 지정합니다. 이 값이 없으면 Tuist는 Tuist 이미지를 사용하는 계정의 첫 번째 프로필을 이름순으로 가져옵니다. 둘 다 기본 브랜치에서 읽습니다.

Struo 작업의 결과는 입력을 기반으로 캐시되며, 여기에는 `prepare`가 설치하는 도구가 포함되지 않습니다. 버전이 고정된 파일을 입력으로 지정하면, 새 버전이 작업을 다시 실행합니다.

러너는 빈 상태로 시작하며, Struo는 캐시된 타겟의 출력을 실행하지 않고 복원합니다. 타겟이 홈 디렉터리 등 다른 위치에 설치한 도구가 누락되어, 해당 도구가 필요한 후속 타겟이 실패할 수 있습니다. `prepare`에 도구를 설치하거나, 도구를 설치하는 타겟의 출력으로 만드세요.

```python
genrule(
    name = "prettier",
    srcs = ["prettier-version.txt"],
    outs = ["prettier"],
    cmd_bash = "npm install --global --prefix $@ prettier@$$(cat $<)",
)

genrule(
    name = "format",
    srcs = glob(["src/**/*.js"]),
    tools = ["prettier"],
    outs = ["format.log"],
    cmd_bash = "$(location prettier)/bin/prettier --check $(SRCS) > $@",
)
```

Struo 작업은 러너의 환경을 상속하지 않습니다. `genrule`에 필요한 내용을 `env`로 설정하거나, 스크립트가 도구를 찾도록 하세요.

## 시크릿 {#secrets}

패키지를 게시하거나 배포하는 워크플로에는 자격 증명이 필요합니다. 자격 증명을 <.localized_link href="/guides/features/remote-builds#secrets">볼트</.localized_link>에 보관하고, 다음 위치에서 저장소의 워크플로에 볼트를 연결하세요. **Settings > Vaults**, 또는 CLI:

```bash
tuist secret vault create releases
tuist secret set NPM_TOKEN --vault releases
tuist secret vault connect releases --repository acme/app
```

다음 머신만 **기본 브랜치로의 푸시** 가 실행되는 머신은 환경 변수로 시크릿을 수신합니다. 풀 리퀘스트, 다른 브랜치, 태그, API 또는 MCP 서버를 통해 시작된 실행은 절대 시크릿을 수신하지 않으며, 로그에 해당 사실이 표시됩니다. 이러한 푸시를 다시 실행하면 동일한 커밋을 실행하므로 시크릿을 수신합니다.

기본 브랜치에 푸시할 수 있는 모든 사용자는 워크플로 실행 내용을 변경할 수 있으므로 시크릿을 읽을 수 있습니다. 볼트를 연결하기 전에 브랜치를 보호하고 리뷰를 요구하세요.

타겟은 러너의 환경을 볼 수 없습니다. 타겟 종류에 시크릿을 선언하면 필요한 작업에만 전달됩니다. 이를 `release/publish.star`로 저장하세요.:

```python
npm_token = secret("npm", source = secret_from_env("NPM_TOKEN"))

def _publish_impl(ctx):
    run_action(
        argv = ["bash", ctx["attr"]["script"]],
        inputs = [ctx["attr"]["script"]],
        secrets = {"NPM_TOKEN": npm_token},
        cacheable = False,
    )
    return {"label_id": ctx["label"]["id"]}

publish_script = target_kind(
    docs = "Runs a script that publishes a release.",
    attrs = [attr("script", "string", required = True, docs = "Path of the script from the workspace root.")],
    verbs = [verb("run", ["default"])],
    impl = _publish_impl,
)
```

그런 다음 기본 브랜치가 변경될 때 실행합니다.

```python
load("release/publish.star", "publish_script")

publish_script(name = "publish", script = "scripts/publish.sh")

trigger(
    id = "publish",
    on = {"event": "vcs.ref_changed", "refs": ["refs/heads/main"]},
    invoke = [{"target": "publish", "verb": "run", "configuration": LINUX}],
)
```

시크릿이 없으면 작업이 실행되지 않고 실패하므로, 풀 리퀘스트의 트리거에서 이러한 타겟을 호출하지 마세요.

시크릿을 선언하면 실수로 다른 타겟에 전달되는 것을 방지할 수 있습니다. 하지만 타겟 간의 완전한 격리는 아닙니다. 동일한 `invoke` 항목의 모든 타겟과 해당 `prepare` 스크립트는 동일한 머신에서 동일한 사용자로 실행됩니다. Tuist와 Struo는 로그의 값을 마스킹하지만, 타겟이 작성하는 파일에서는 마스킹하지 않습니다.

동일한 저장소에 연결된 두 볼트는 동일한 이름의 시크릿을 보유할 수 없습니다. 모든 전달 내역은 시크릿을 수신한 러너 작업과 함께 볼트의 <.localized_link href="/guides/features/remote-builds#secrets-access">로그</.localized_link>에 기록됩니다. GitHub에서 저장소 이름을 변경하면 연결도 함께 이동하며, 이전 이름을 사용하는 다른 새 저장소는 아무것도 수신하지 않습니다.

## 풀 리퀘스트 및 보안 {#security}

- 풀 리퀘스트의 트리거는 기본 커밋에서 읽히므로 풀 리퀘스트가 자체 워크플로를 변경할 수 없습니다. `struo.star`의 트리거 변경 사항은 병합되면 적용됩니다.
- 포크에서 발생한 풀 리퀘스트는 실행을 시작하지 않습니다.
- 기본 브랜치로의 푸시만 해당 저장소에 연결된 프로젝트의 캐시에 기록할 수 있습니다. 다른 모든 실행은 캐시를 읽기만 합니다.
- 기본 브랜치로의 푸시만 <.localized_link href="/guides/features/workflows#secrets">시크릿</.localized_link>을 수신합니다..
- 풀 리퀘스트의 최신 커밋은 이전 커밋의 실행을 취소합니다.

워크플로가 통과될 때까지 병합을 차단하려면, 해당 브랜치의 보호 규칙에 `tuist/workflows/<branch>` 검사를 요구하세요. 예를 들어 `main`의 경우 `tuist/workflows/main`입니다. 각 기본 브랜치에는 자체 검사가 있으므로, 동일한 커밋을 가진 다른 브랜치로의 풀 리퀘스트는 해당 검사를 통과할 수 없습니다. 푸시에도 `tuist/workflows (push to main)`과 같은 자체 검사가 있습니다. 트리거를 시작하지 않는 풀 리퀘스트는 건너뛰기로 보고되며, GitHub에서 이를 허용합니다.

## 캐시 사용 {#cache}

저장소를 Tuist 프로젝트에 연결한 다음, `struo.star`에 프로젝트 이름을 지정하여 머신과 실행이 서로의 결과를 재사용하도록 합니다.

```python
infrastructure(name = "tuist", kind = "tuist", account = "acme", project = "app")
use_infrastructure(cache = {"provider": "tuist"})
```

러너는 연결된 리포지토리의 프로젝트에만 로그인되며, 리포지토리가 없으면 로그인되지 않습니다.

## API 및 MCP {#api}

해당 [API](https://tuist.dev/api/docs) 실행을 시작하고, 나열하고, 읽고, 취소하고, 재실행합니다. <.localized_link href="/guides/features/agentic-coding/mcp">MCP 서버</.localized_link>에는 각 작업용 도구가 있습니다. 실행의 `jobs`는 `invoke` 항목입니다. 각 항목에는 `workflow_job_id`가 있으며, 러너 API와 `tuist runner job logs`는 이를 통해 로그를 반환합니다.

## 제한 사항 {#limitations}

워크플로는 아직 `invoke` 항목 간의 종속성, 경로 필터, 서비스 컨테이너, 업로드된 아티팩트, 병합 대기열, `schedule` 시간표를 지원하지 않습니다.
