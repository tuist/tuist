# Tuist Sandboxes for Paseo

Create one Linux and one macOS sandbox per Paseo controller and Tuist account. Each runs its own Paseo daemon and Codex, with an empty `~/workspace` directory. Files, terminals, agent sessions and provider sign-ins live on the remote host. The plugin doesn't copy a local repository or forward your model credentials.

## Install

Use Paseo 0.23 or newer and Node.js 24. On the machine running your controller, sign in with `tuist auth login` or supply `TUIST_TOKEN` with `account:sandboxes:write`. Set `TUIST_ACCOUNT_HANDLE` to the account that should pay for compute. `TUIST_URL` defaults to `https://tuist.dev`. These variables must be available to the **daemon**, not just the install command. For example, start a standalone controller in a terminal with `TUIST_ACCOUNT_HANDLE=your-handle paseo daemon run`.

Enable plugins under **Settings → Plugins**. Run `paseo plugin add npm:@tuist/paseo-sandbox` on the controller and allow the plugin in your Paseo client. Only install on a trusted controller: Paseo plugins run unsandboxed, and users with daemon management access can operate both machines.

## Use a remote workspace

1. Open **Tuist Sandboxes** and choose **Create** next to Linux or macOS. The controller registers the remote host through Paseo's encrypted relay. Both machines need outbound relay access. No public daemon port is required.
2. Choose **Open workspace**. Clone your project in the remote terminal and sign in there with `codex login --device-auth`. Start a chat in Paseo as usual. Other providers need their CLIs and credentials on the remote host.
3. On macOS, choose **Simulator** in Tuist Sandboxes. It reuses a booted iPhone or boots an available one. Run your app on that device with Xcode's command-line tools. The interactive `serve-sim` preview opens in the desktop workspace browser or an external browser on other clients. Its URL contains credentials for a members-only port and the simulator. Don't share it. Close the preview before pausing.
4. **Pause** stops compute charges. Closing Paseo does not. Each new session runs for up to six hours. **Resume** reuses the sandbox and workspace, including after a setup failure. Files survive a pause, but running processes may need restarting after archival. **Delete** permanently removes the sandbox and its Paseo host. Uninstalling the plugin does not delete sandboxes.

The plugin stores sandbox, command, host and workspace IDs in the controller's plugin data directory. Paseo stores relay connections in its host registry. This is another client of Tuist's existing sandbox API, so it uses the existing sandbox activation signal and collects no additional telemetry.

## Development

From the Tuist repository root, run `paseo plugin install "$PWD/paseo-sandbox"` to use a local checkout. In `paseo-sandbox`, run `aube install --frozen-lockfile`, `aube run typecheck` and `aube run test`. Reload local edits with `paseo plugin reload tuist-sandbox`.

For a staging smoke test, start a disposable controller with a fresh `PASEO_HOME`, `TUIST_URL=https://staging.tuist.dev`, a staging account and its token. Install the plugin, create each host and write a file in each Paseo terminal. Open the simulator, tap Settings and close the preview. Pause both, reload the plugin and resume. After at least a minute, check the files in new terminals and run an Xcode test on the Mac. Delete both through the plugin and check `paseo host ls` and Tuist for leftovers.

## Releases

Keep `package.json` at `0.0.0`. On main, `feat(paseo-sandbox)` and `fix(paseo-sandbox)` commits trigger a release. The workflow uses git-cliff to select the version, loads the packed plugin in Paseo, publishes to npm with provenance and tags the tested commit as `paseo-sandbox@<version>`.

The npm trusted publisher is `tuist/tuist`, workflow `paseo-sandbox-release.yml`, environment `npm-publish`. If publishing fails during bootstrap, configure the publisher and rerun the failed jobs on the original release run.
