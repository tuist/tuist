# e2e on a Tuist iOS simulator

Run e2e from Linux or macOS against an iOS simulator in a Tuist Mac sandbox. The smoke test launches Settings, checks the foreground app, and captures a screenshot. It uses no model or model API key.

You need Node.js 24.8+, a recent Tuist CLI with `sandbox port-forward`, and a Tuist account with macOS sandbox access. Sign in with `tuist auth login` or supply a `TUIST_TOKEN` scoped to `account:sandboxes:write`.

First [pack the adapter from source](../../e2e/README.md#pack-from-source), then run from this directory:

```sh
npm install
npm install --no-save ../../e2e/tuist-e2e-0.0.0.tgz
export TUIST_ACCOUNT_HANDLE=your-account
npm test -- --target ios
```

The example expects iOS 26.5 and an iPhone 17 Pro. Set `TUIST_E2E_RUNTIME` to a different installed CoreSimulator runtime identifier if needed. For your own app, set the target's `app.appPath` to a built simulator `.app` bundle. This example doesn't build the app.

For computer use, register `npx e2e mcp --target ios` as a stdio MCP server with this directory as its working directory. Open an `ios` session, use `observe` to find General in Settings, tap it by node ID, and take a `screenshot`. Close the session when finished.

The provider allocates one billable Mac per worker, uses Tuist's authenticated loopback port forward, and deletes the sandbox on test or session teardown. The sandbox has a 30-minute runtime limit if the client dies before it can delete it.
