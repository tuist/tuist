---
{
  "title": "Pi Roam",
  "titleTemplate": ":title · Sandboxes · Features · Guides · Tuist",
  "description": "Add Tuist Mac and Linux sandboxes to Pi Roam, so its sessions can build and test apps with Xcode."
}
---
# Pi Roam {#pi-roam}

Add a Tuist <.localized_link href="/guides/features/sandboxes">sandbox</.localized_link> to Pi Roam as a machine, and work in it from any session: on a Mac with Xcode, or on Linux. Pi edits files and runs commands there, and you can open the same machine's files and terminals next to the conversation.

## Requirements {#requirements}

- Pi Roam 1.11 or later, on a Pi you own. Only owners can install plugins and add sandboxes.
- A Tuist account.

## Install the plugin {#install}

1. In Pi Roam, open **Settings → Plugins** and click **Add plugin**.
2. Enter `npm:@tuist/pi-sandbox` and click **Look up**.
3. Click **Install**.

## Add a sandbox {#add}

1. In **Settings**, click **New here**, then **Machines**, and choose **Tuist sandbox**.
2. Click **Sign in with Tuist**. Tuist opens in a new tab. Check that it shows the same code as Pi Roam, and approve.
3. Back in Pi Roam, choose macOS or Linux and the Tuist account to use. On macOS, you can also enter an Xcode version.
4. Click **Make**. A Linux sandbox takes a few seconds, and a Mac up to a minute.

You only sign in once. The next sandbox you add starts at step 3.

## Work in the sandbox {#work}

Open a session and send a first message. Then click the computer icon that appears below the message box, and choose **Tuist sandbox** and a folder. Ask Pi to run `xcodebuild -version`, or `uname -a` on Linux.

The sandbox starts without your code, so ask Pi to clone your repository first. To run commands yourself, click **+** at the top of the session and choose **Terminals**.

## Pausing and deleting {#pausing}

A sandbox pauses about two hours after you last use it. Its files stay, but running commands stop. It's free while paused, and resumes the next time you or Pi use it. A tab or terminal you leave open doesn't keep it running, but opening one of its sessions can resume it.

To delete a sandbox and its files, open it in **Settings** and click **Delete**.
