---
{
  "title": "Paseo",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Open Linux and macOS workspaces in Paseo, run Codex and interact with an iOS Simulator in a Tuist sandbox."
}
---
# Paseo {#paseo}

The Tuist plugin adds remote workspaces to [Paseo](https://paseo.sh). Choose Linux for a shell, Git and Codex, or macOS to build and test Apple apps with Xcode. Each <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> appears as a connected host in Paseo.

## Connect your Tuist account {#connect}

Use Paseo 0.23 or later, Node.js 24 and npm on the machine running your Paseo daemon. Sign in with the Tuist CLI and set `TUIST_ACCOUNT_HANDLE` to the account that will pay for compute. For example, to start a standalone daemon:

```bash
tuist auth login
TUIST_ACCOUNT_HANDLE=your-account paseo daemon run
```

If your daemon already runs as a service, set `TUIST_ACCOUNT_HANDLE` in its environment and restart it. Instead of the CLI session, you can give the daemon a `TUIST_TOKEN` with `account:sandboxes:write`. Only use a trusted daemon. People who can manage it can also operate your sandboxes.

## Install the plugin {#install}

Enable plugins in **Settings → Plugins**. In a second terminal on the daemon machine, run:

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

Allow the plugin in Paseo. Open **Tuist Sandboxes** in the sidebar and select **Create** next to Linux or macOS. The plugin installs Paseo and Codex from npm in the sandbox and connects it through Paseo's encrypted relay. Both machines need outbound access to the relay.

## Start a session {#session}

When the sandbox shows **Online**, choose **Open workspace**. The workspace starts empty. In its terminal, clone your repository and sign in to Codex:

```bash
git clone https://github.com/your-org/your-repo.git .
codex login --device-auth
```

Start a chat in Paseo and ask Codex to run your tests. Files, agent history and provider credentials live in the sandbox. The plugin doesn't copy your local checkout or forward your local model credentials.

## Use the iOS Simulator {#simulator}

Choose **Simulator** on the macOS row. The plugin reuses a running iPhone or boots one, then starts `serve-sim` from npm. Run your app on that device from the workspace. You can tap and type in the preview in Paseo's desktop browser panel or your external browser. Keep the preview URL private because it contains access credentials.

## Stop compute charges {#pause}

You can keep one Linux and one macOS sandbox per account on each Paseo daemon. Sessions run for up to six hours, even if you close Paseo. Close any simulator preview and choose **Pause** to stop compute charges. **Resume** keeps your files, though you may need to restart processes after archival.

Choose **Delete** to permanently remove the sandbox, its files and agent history. Uninstalling the plugin leaves your sandboxes in Tuist.
