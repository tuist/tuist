## CI에서 빌드 인사이트 {#continuous-integration}

CI에서 빌드 인사이트를 추적하려면 CI가 <.localized_link href="/guides/server/authentication#continuous-integration">인증되어 있는지 확인하세요.</.localized_link>.

xcodebuild 기반 CI의 경우 다음을 수행해야 합니다:
- 사용 <.localized_link href="/cli/xcodebuild#tuist-xcodebuild">`tuist xcodebuild`</.localized_link> 호출 시 `xcodebuild` 동작.
- 추가 `-resultBundlePath` 명령에 `xcodebuild` 옵션을 추가하세요.

이 없으면 `-resultBundlePath`, 필수 활동 로그 및 결과 번들이 생성되지 않으며 `tuist inspect build` 빌드를 분석할 수 없습니다.
