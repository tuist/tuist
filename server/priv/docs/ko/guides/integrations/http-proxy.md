---
{
  "title": "HTTP 프록시",
  "titleTemplate": ":title | 통합 | 가이드 | Tuist",
  "description": "HTTPS_PROXY 또는 HTTP_PROXY가 설정된 경우 Tuist가 기업 프록시를 통해 HTTP 트래픽을 라우팅하는 방법을 알아보세요."
}
---
# HTTP 프록시 {#http-proxy}

환경 변수에 `HTTPS_PROXY` 또는 `HTTP_PROXY`가 설정되면, Tuist는 관리하는 HTTP 연결을 해당 프록시를 통해 자동으로 라우팅합니다. 이는 추가 구성 없이 Tuist CLI와 Tuist Gradle 플러그인 모두에 적용됩니다.

이 동작은 `curl`이 사용하는 규칙과 일치하며, `git` 및 대부분의 개발자 도구와 동일하므로, 다른 도구에서 이미 이러한 변수를 설정하는 환경이라면 Tuist에서도 기본적으로 바로 작동합니다.

## 프록시 대상 {#what-is-proxied}

Tuist가 소유한 HTTP 클라이언트만 프록시를 통해 라우팅됩니다.

- 캐시, Previews, 분석 및 Registry 엔드포인트,
- 및 Gradle 플러그인이 Tuist 서비스(원격 빌드 캐시, 빌드 인사이트, 테스트 인사이트, 테스트 격리, 테스트 샤딩)로 보내는 호출입니다.

## 및 Gradle 플러그인이 Tuist 서비스(원격 빌드 캐시, 빌드 인사이트, 테스트 인사이트, 테스트 격리, 테스트 샤딩)로 보내는 호출입니다. {#variable-lookup-order}

및 Gradle 플러그인이 Tuist 서비스(원격 빌드 캐시, 빌드 인사이트, 테스트 인사이트, 테스트 격리, 테스트 샤딩)로 보내는 호출입니다.

1. `HTTPS_PROXY`
2. `https_proxy`
3. `HTTP_PROXY`
4. `http_proxy`

값은 `http://proxy.corp:8080`과 같은 URL이어야 합니다. 인라인 자격 증명(`http://user:password@proxy.corp:8080`)도 지원됩니다.
