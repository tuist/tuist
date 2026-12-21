# @tuist/e2e

Run [e2e](https://e2e.com/docs) from Linux or macOS against iOS simulators on Tuist Mac sandboxes. The provider works with both `e2e run` and `e2e mcp`.

You need Node.js 22.22.3+ on the 22.x line, or Node.js 24.8+, a recent Tuist CLI with `sandbox port-forward` on `PATH`, and a Tuist account with macOS sandbox access. Run `tuist auth login` or provide a `TUIST_TOKEN` scoped to `account:sandboxes:write`.

```ts
import { mobile } from '@e2e-dev/mobile';
import { tuistSimulators } from '@tuist/e2e';

export default {
  workers: 1,
  cleanupTimeout: 60_000,
  targets: [{
    name: 'ios',
    engine: mobile({ platform: 'ios', device: tuistSimulators({ account: 'acme' }) }),
    app: { appPath: './artifacts/MyApp.app' },
  }],
};
```

Use an Apple silicon **simulator** `.app` bundle, not an `.ipa` or a build for physical devices. The adapter doesn't compile your app. For a system app already on the simulator, use `app.bundleId` instead. Set `TUIST_ACCOUNT_HANDLE` to leave `account` out of the config. The defaults are Xcode 26.6, iOS 26.5, and iPhone 17 Pro. If you pass `xcode`, `runtime`, or `device`, choose a compatible combination; `runtime` and `device` are CoreSimulator identifiers.

Run `npx e2e run --target ios` or register `npx e2e mcp --target ios` as a stdio MCP server. Each worker gets a billable Mac and talks to it over an authenticated loopback tunnel. The provider deletes the Mac on release or failed setup. The 30-minute sandbox runtime limit is a backstop if the client is killed before it can clean up.

## Pack from source

With [mise](https://mise.jdx.dev/) installed and this checkout trusted, run these commands from the repository root. They create `e2e/tuist-e2e-0.0.0.tgz` without publishing it.

```sh
(cd e2e && mise install --locked node aube && mise exec node aube -- aube install --frozen-lockfile && mise exec node aube -- npm pack)
```

Install the resulting tarball into your e2e project with `npm install -D /path/to/tuist-e2e-0.0.0.tgz`.

## Release to npm

The release workflow on `main` checks the package, publishes the first release as `0.1.0` with npm trusted publishing, and tags the tested commit as `e2e@0.1.0`. The shared Tuist release checker calculates later versions from scoped `e2e` commits.

For the first release, restrict the GitHub `npm-publish` environment to deployments from the `main` branch. Publish a minimal `@tuist/e2e@0.0.0` placeholder with `npm publish --access public --tag stage` to create the npm package record. Then add a GitHub Actions [trusted publisher](https://docs.npmjs.com/trusted-publishers/) in the [package settings](https://www.npmjs.com/package/@tuist/e2e/access): owner `tuist`, repository `tuist`, workflow `e2e-release.yml`, environment `npm-publish`. If the first run on `main` fails before npm is configured, rerun it after setup. Wait for `0.1.0` before directing users to install from npm: the placeholder contains no SDK and may be visible as the default version until then.
