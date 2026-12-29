# OpenCode sandbox plugin

OpenCode plugin that replaces OpenCode's file and shell tools with ones that run in a Tuist sandbox through `@tuist/ai-sdk-sandbox`. One default export serves both plugin APIs: OpenCode 2 reads `id` and `setup`, OpenCode 1 (1.18.29+) calls `server`. Keep the two in step when a tool changes.

- Run from `opencode-sandbox/` with Node 24 (`mise.toml`): `aube run typecheck`, `aube run test`, `aube run build`.
- The package does not depend on `@opencode-ai/plugin` or `@opencode/plugin`: their `effect` dependency fails aube's trust policy. `src/index.ts` declares the host shapes it uses; check changes against a real OpenCode 1 (`opencode-ai`) and 2 (`@opencode/cli`) run, with a scripted OpenAI-compatible provider as the model.
- `src/auth.ts` is a copy of `pi-sandbox/src/auth.ts`, and the device scripts in `src/simulator.ts` copy `pi-sandbox/src/simulator.ts`. Change them together.
- Published to npm as `@tuist/opencode-sandbox` by `.github/workflows/opencode-sandbox-release.yml`; only `feat(opencode-sandbox)` and `fix(opencode-sandbox)` commits release. `package.json` stays `0.0.0`. Imports in `src/` need `.js` extensions (NodeNext).
