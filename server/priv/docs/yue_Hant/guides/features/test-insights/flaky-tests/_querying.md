## 查詢不穩定測試與隔離狀態 {#querying}

### CLI {#querying-cli}

`tuist test case` 指令樹公開了 Tuist 追蹤測試案例嘅所有資料：

```sh
tuist test case list --flaky                       # only flaky test cases
tuist test case list --quarantined                 # only muted or skipped test cases
tuist test case show <test_case_id>                # detail: flakiness rate, last status, run counts
tuist test case events <test_case_id>              # audit log: marked_flaky, muted, skipped, ...
tuist test case run list <test_case_id>            # run history with status and duration
tuist test case run show <test_case_run_id>        # single run, including failure breakdown
```

所有指令均接受 `--json` 參數用嚟編寫腳本。

### REST API {#querying-rest-api}

同樣嘅資料可透過 HTTP 取得。請參閱 [測試案例端點](https://tuist.dev/api/docs#tag/test-cases) 喺 API 參考文件中查閱完整嘅路由、篩選條件及回應欄位列表。若要變更測試案例嘅狀態（標記或取消標記為不穩定、設為靜音、跳過），請傳送 `PATCH /api/projects/{account_handle}/{project_handle}/tests/test-cases/{test_case_id}` 並附上 `is_flaky` 或 `state` 參數。同樣嘅變更亦可透過 `tuist test case update` 指令及 `update_test_case` MCP 工具進行。
