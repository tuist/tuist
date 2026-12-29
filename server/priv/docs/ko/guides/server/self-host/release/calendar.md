---
{
  "title": "릴리스 캘린더",
  "titleTemplate": ":title | 자체 호스팅 | 서버 | 가이드 | Tuist",
  "description": "Tuist 서버 및 Kura의 현재 버전, 최근 릴리스 이력, 예정된 안정 릴리스 일정을 안내합니다."
}
---

# 릴리스 캘린더 {#release-calendar}

서버와 Kura의 현재 버전, 최근 릴리스, 예정된 릴리스 일정을 확인하세요. 채널 보장, 이미지 고정, 백포트 정책은 <.localized_link href="/guides/server/self-host/release/channels">릴리스 채널</.localized_link>을 참조하세요..

안정 버전 승격은 <.localized_link href="/cli/release/calendar">CLI 릴리스 트레인</.localized_link>과 함께 매주 월요일 06:00 UTC에 예정되어 있습니다. 다음 릴리스 후보는 예정된 승격이 성공적으로 완료된 후에만 분기됩니다. 실패 시 각 구성 요소가 독립적으로 지연될 수 있으며, 관리자는 일정과 관계없이 배포할 수 있습니다. 향후 일정은 계획이며, 약속된 배포 시간이 아닙니다.

패치 릴리스와 백포트는 주간 일정이 아닌 필요에 따라 배포됩니다. 아래 이력에는 배포된 릴리스의 릴리스 노트 및 실제 배포일로 연결되는 링크가 포함되어 있습니다.

<.release_status status={@release_status} components="server,kura" />
