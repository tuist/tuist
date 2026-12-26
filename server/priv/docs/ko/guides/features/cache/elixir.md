---
title: Elixir 캐시
titleTemplate: ":title · 캐시 · 가이드 · Tuist"
description: Elixir 프로젝트의 의존성 캐싱을 활성화하고 Mix를 계속 사용하세요.
---

# Elixir 캐시

Tuist는 컴파일된 의존성을 로컬과 CI 빌드 간에 재사용합니다. 한 번 활성화하면
Mix를 계속 사용하며 `mix compile` 및 `mix test`.

## 설정하기

따라하기 <.localized_link href="/guides/get-started/elixir-project#set-up-tuist">Elixir 시작하기</.localized_link> 한 번만 설정하면 됩니다. 공유 설정을 통해 빌드 및 테스트 인사이트와 함께 의존성 캐싱이 활성화되므로 추가 캐시 설정이 필요 없습니다.

`cache: true` 지원되는 Hex 및 Git 의존성을 자동으로 선택하므로
목록에 추가할 필요가 없습니다. 네이티브/사용자 정의 컴파일 및 로컬 의존성은
Mix를 통해 정상적으로 계속 진행됩니다. 애플리케이션의 소스 파일은 캐시되지 않습니다.

## 평소처럼 빌드하기

```sh
mix compile
mix test
```

의존성 컴파일이 필요할 때 Tuist는 로컬 캐시를 확인한 다음 공유
원격 캐시를 확인합니다. 캐시 미스 시 정상적으로 컴파일되고 결과가 향후 빌드를 위해 저장됩니다.
Mix에서 최신으로 간주되는 선택된 지원 의존성은 컴파일된 출력이 존재하고 유효할 경우 로컬
히트로 간주되며 캐시 조회가
필요 없습니다. 인증 또는 캐시를 사용할 수 없는 경우에도 Mix는 정상적으로 컴파일을 진행합니다.

## 캐시 히트 확인하기

열기 **Mix 캐시** 대시보드에서 히트율, 전송 및 최근
빌드를 확인하세요. 빌드의 **Mix 캐시** 탭을 선택하여 어떤 작업이 히트 또는 미스되었는지 확인하세요.
**CAS 출력** 은 실제 원격 다운로드 및 업로드를 표시합니다. 로컬 히트는
원격 전송 기록을 생성하지 않습니다. 이미 최신인 출력을 재사용하면 히트율에는 기여하지만
전송 바이트, 복원 지연 시간 또는 절약된 예상 시간은 기록되지 않습니다.

복원을 테스트하려면 지원되는 의존성의 컴파일된 출력을 정리하고 다시 빌드하세요:

```sh
mix deps.clean nimble_options --build
mix compile
```

대체 `nimble_options` 를 프로젝트에서 사용 중이며 이미
캐시가 채워진 의존성으로 바꾸세요. 동일한 Mix 환경과 컴파일러 설정을 유지하세요.

## 필요한 경우에만 사용자 정의

대부분의 프로젝트는 `cache: true`설정을 그대로 유지할 수 있습니다. 예외 사항은 키워드 목록을 사용해 설정하세요:

```elixir
tuist: [
  project: "your-account/your-project",
  cache: [exclude: [:a_dependency_with_compile_time_side_effects]]
]
```

- **추가 컴파일 시간 입력:** 를 사용해 외부 파일을 선언하고 `inputs: ["schemas"]`
  환경 변수는 `env: ["COMPILER_OPTION"]`.
- **로컬 전용:** set `remote: false`.
- **원격 업로드 없음:** set `upload: false`. 서버 권한이 여전히 접근을 제어합니다.
- **캐싱 비활성화:** set `cache: false`.

> [!IMPORTANT]
> 컴파일은 임의의 Elixir 코드를 실행할 수 있습니다. 추가 입력을 선언하고
> 시간이나 네트워크에 종속된 코드 또는 부작용이 있어 매 빌드마다 실행되어야 하는 의존성은 제외하고
> 합니다. 캐시된 아티팩트에는 시크릿이 포함될 수 있으며 캐시 작성자는
> 신뢰할 수 있는 코드 생성자입니다. 신뢰할 수 없는 작업에 캐시 쓰기 자격 증명을 부여하지 마세요.

의존성 선택, 다양한 체크아웃 경로 간 재사용, 문제 해결
및 구현 세부 정보는 다음을 참조하세요.
<.localized_link href="/guides/features/cache/elixir-advanced">고급 Elixir 캐시 구성</.localized_link>.
