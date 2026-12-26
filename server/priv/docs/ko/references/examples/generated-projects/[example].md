---
{
  "editLink": false,
  "titleTemplate": ":title · 예시 · 참고 자료 · Tuist"
}
---
<script setup>
import { useData } from 'vitepress'

// params is a Vue ref
const { params } = useData()

</script>

<!-- @content -->

<a :href="params.url" target="blank">예시 확인하기</a>
