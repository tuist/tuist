## 不安定なテストおよび隔離されたテストの状態のクエリ {#querying}

### CLI {#querying-cli}

`tuist test case` コマンドツリーは、Tuistがテストケースについて追跡するすべての情報を公開します:

```sh
tuist test case list --flaky                       # only flaky test cases
tuist test case list --quarantined                 # only muted or skipped test cases
tuist test case show <test_case_id>                # detail: flakiness rate, last status, run counts
tuist test case events <test_case_id>              # audit log: marked_flaky, muted, skipped, ...
tuist test case run list <test_case_id>            # run history with status and duration
tuist test case run show <test_case_run_id>        # single run, including failure breakdown
```

これらはすべてスクリプト用途で `--json` を受け付けます。

### REST API {#querying-rest-api}

同じデータはHTTP経由でも利用できます。APIリファレンスの [テストケースエンドポイント](https://tuist.dev/api/docs#tag/test-cases) にある完全なルート、フィルター、およびレスポンスフィールドのリストを参照してください。テストケースの状態を変更する（不安定なテストとしてのマーク・マーク解除、ミュート、スキップ）には、`is_flaky` または `state` を含めて `PATCH /api/projects/{account_handle}/{project_handle}/tests/test-cases/{test_case_id}` を送信します。同じ変更は `tuist test case update` および `update_test_case` MCPツールとしても利用できます。
