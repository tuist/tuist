# tuist-rex

Rex plugin (`@tuist/rex`): Lua actions in `lua/tuist-rex/init.lua` open Rex panes that run the
`tuist-rex` Node program, which drives sandboxes through the `tuist` CLI.

- Never add authentication or API calls here; go through the `tuist` CLI so sign-in stays the CLI's.
- Keep it plain Node ESM with no build step; `npm test` runs `node --test`.
- Only pause or delete sandboxes recorded under `$XDG_STATE_HOME/tuist-rex/created`.
- After changing the Lua, run `rex config check` on a config that loads it.
- `registry/tuist-rex.json` is the entry for the Rex plugin registry
  (bedirhangull/rex-plugin-registry `plugins/`); it must pass that registry's `plugin.schema.json`.
- Activation: the first completed action is creating a sandbox, which the existing sandbox-create
  signal already counts, so tuist-rex adds no signal of its own.
