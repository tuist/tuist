---
{
  "title": "Paseo",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Open Linux and macOS workspaces in Paseo, run coding agents and try your app in a live simulator."
}
---
# Paseo {#paseo}

The Tuist plugin adds remote workspaces to [Paseo](https://paseo.sh). Choose Linux for a shell, Git and Codex, or macOS to build and test Apple apps with Xcode. Each <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> appears as a connected host in Paseo.

## Connect your Tuist account {#connect}

Use Paseo 0.23 or later, Node.js 24 and npm. On the machine running your Paseo daemon, sign in with `tuist auth login`. Only use a trusted daemon. People who can manage it can also operate your sandboxes.

## Install the plugin {#install}

Enable plugins in **Settings → Plugins**. On the daemon machine, run:

```bash
paseo plugin add npm:@tuist/paseo-sandbox
```

Allow the plugin in Paseo and open **Tuist Sandboxes** in the sidebar. Under **Billing organization**, choose your personal account or an organization. If you have only one option, Paseo selects it automatically. Paseo remembers your choice on this device.

Select **Create** next to Linux or macOS. The plugin installs Paseo and Codex from npm in the sandbox and connects it through Paseo's encrypted relay. Both machines need outbound access to the relay.

![Paseo showing Linux and macOS online, with a workspace for each host in the sidebar](/marketing/images/changelog/2026.12.29-paseo.webp)

## Start a session {#session}

When the sandbox shows **Online**, select the folder icon (**Open workspace**). The terminal and agents run in the sandbox. Each new workspace starts empty, without your local checkout or credentials. Your files and agent history stay there between sessions.

## Simulator {#simulator}

Select the phone icon (**Simulator**) next to macOS. Paseo opens a live preview of the running simulator or starts one for you. Ask your agent to build and run your app on that device.

![The live iPhone preview with the streaming device selected in the device list](/marketing/images/changelog/2026.12.29-paseo-simulator.webp)

You can tap and type in the preview in Paseo's desktop browser panel or your external browser. Keep the preview URL private because it contains access credentials.

## Stop compute charges {#pause}

You can keep one Linux and one macOS sandbox per account on each Paseo daemon. Sessions run for up to six hours, even if you close Paseo. Close any simulator preview and choose **Pause** to stop compute charges. **Resume** keeps your files, though you may need to restart processes after archival.

Choose **Delete** to permanently remove the sandbox, its files and agent history. Uninstalling the plugin leaves your sandboxes in Tuist.
