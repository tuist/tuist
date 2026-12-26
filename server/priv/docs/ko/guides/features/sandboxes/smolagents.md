---
{
  "title": "smolagents",
  "titleTemplate": ":title · 샌드박스 · 기능 · 가이드 · Tuist",
  "description": "tuist-smolagents 패키지를 사용하여 smolagents CodeAgent가 작성한 코드를 Linux 또는 Xcode가 설치된 macOS의 Tuist Sandboxes에서 실행합니다."
}
---
# smolagents {#smolagents}

[smolagents](https://huggingface.co/docs/smolagents) 는 Hugging Face의 에이전트 라이브러리입니다. `CodeAgent`는 각 작업을 Python 코드로 작성하며, [코드 실행기](https://huggingface.co/docs/smolagents/tutorials/secure_code_execution) 가 해당 코드를 실행할 위치를 결정합니다. `tuist-smolagents` 패키지는 이 코드를 Linux 또는 Xcode가 설치된 Mac의 Tuist <.localized_link href="/guides/features/sandboxes">샌드박스</.localized_link>에서 실행하여 `CodeAgent`가 Apple 플랫폼 코드를 빌드하고 테스트할 수 있게 합니다. 모델은 여전히 로컬 머신에서 실행되며, 에이전트의 코드와 출력값만 샌드박스를 오갑니다.

## 설치 {#install}

```bash
pip install tuist-smolagents
```

이 패키지에는 Python 3.10 이상과 `smolagents` 1.25.0 이상이 필요합니다.

## 인증 {#authenticate}

`account:sandboxes:write` 스코프를 포함한 <.localized_link href="/guides/server/authentication#account-tokens">계정 토큰</.localized_link>을 생성하고, 계정 핸들과 함께 설정하세요:

```bash
tuist account tokens create my-account --scopes account:sandboxes:write --name smolagents
export TUIST_TOKEN=<the token>
export TUIST_ACCOUNT_HANDLE=my-account
```

코드에서 `token` 및 `account_handle`로 직접 전달할 수도 있습니다..

## 샌드박스에서 CodeAgent 실행 {#agent}

에이전트에 `executor`로 `TuistExecutor`를 전달합니다. 에이전트를 컨텍스트 관리자로 사용하면 에이전트가 종료될 때 샌드박스가 삭제됩니다. 다음 에이전트는 Mac에서 Swift 툴체인을 확인합니다:

```python
from smolagents import CodeAgent, InferenceClientModel
from tuist_smolagents import TuistExecutor

executor = TuistExecutor(platform="darwin", additional_imports=["subprocess"])
with CodeAgent(
    model=InferenceClientModel(),
    tools=[],
    executor=executor,
    additional_authorized_imports=["subprocess"],
) as agent:
    agent.run("Which Swift version is installed? Run `xcrun swift --version`.")
```

샌드박스는 에이전트를 위해 하나의 Python 프로세스를 유지하므로, smolagents의 다른 실행기와 마찬가지로 변수와 import가 한 단계에서 다음 단계로 전달됩니다. 각 단계의 로그에는 `xcodebuild`나 `swift test`처럼 시작하는 프로세스의 출력이 포함되므로 에이전트가 컴파일러 오류를 확인할 수 있습니다. 컨텍스트 관리자를 사용하지 않을 경우, `agent.cleanup()` 또는 `executor.cleanup()`을 호출하여 샌드박스를 삭제하세요.

`additional_imports`는 샌드박스에서 `pip install`로 설치할 패키지 목록입니다. smolagents는 사용자가 직접 생성한 실행기에 에이전트의 `additional_authorized_imports`를 전달하지 않으므로 두 곳 모두에 목록을 작성해야 합니다. `subprocess`와 같은 표준 라이브러리 모듈은 건너뜁니다.

## Linux 또는 macOS 선택 {#platforms}

`platform`을 `darwin`으로 설정하지 않는 한 샌드박스는 Linux에서 실행됩니다.. `create_kwargs`는 수명, 크기, Xcode 버전 등 샌드박스의 다른 모든 필드를 인수로 받습니다:

```python
executor = TuistExecutor(
    platform="darwin",
    create_kwargs={"xcode_version": "26.1.1", "lifetime_seconds": 3600},
)
```

사용 가능한 버전과 크기에 대해서는 <.localized_link href="/guides/features/sandboxes#xcode">Xcode 선택</.localized_link> 및 <.localized_link href="/guides/features/sandboxes#platforms">Linux 및 macOS</.localized_link>를 참조하세요. 샌드박스의 기본 수명은 2시간이며, `lifetime_seconds`를 통해 최대 하루까지 설정할 수 있습니다.

모든 호스트가 사용 중일 때 실행기는 최대 5분 동안 샌드박스 요청을 계속합니다. `capacity_wait_seconds`로 이 대기 시간을 변경할 수 있습니다.

## 제한 사항 {#limits}

smolagents의 다른 원격 실행기와 마찬가지로 `TuistExecutor`는 관리되는 에이전트를 지원하지 않습니다. 에이전트가 반환하는 값은 JSON으로 전송됩니다. `allow_pickle=True`를 설정하면 pickle만 전달할 수 있는 값도 허용할 수 있지만, unpickling 시 임의의 코드가 실행될 수 있으므로 샌드박스 내 코드를 신뢰하는 경우에만 사용해야 합니다.
