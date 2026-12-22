# Tuist sandboxes

Adds Tuist sandboxes to Pi Roam as machines, so sessions can work in a Linux VM or on a Mac with Xcode. The plugin ships in `@tuist/pi-sandbox` and needs Pi Roam 1.11 or later.

## Use it

Install `@tuist/pi-sandbox` from Pi Roam's Plugins page, then add a **Tuist sandbox** in a workspace's Settings. Press **Sign in with Tuist** and approve in the tab that opens. The form then asks for the system, the Xcode version and the Tuist account. Sessions and Files in that workspace can use the machine from then on.

- Only an owner of the Pi can add a sandbox, because it runs on the owner's Tuist account.
- Pi Roam reads the same sign-in as the Tuist CLI, on the machine where it runs. `TUIST_TOKEN`, `TUIST_ACCOUNT_HANDLE` and `TUIST_URL` work as they do for the rest of this package. Commands in the sandbox never see the credential.
- Tuist bills the sandbox while it runs. Use extends its two-hour lifetime; an idle connection doesn't. When the lifetime ends the sandbox pauses, running commands end, and the next use resumes it with its files. A tab or terminal left open doesn't count as use: a terminal attaches again once something else has resumed the sandbox. Opening a session can resume it, because Pi Roam then reads the session's folder.
- Deleting the machine deletes the sandbox.

## Develop

`aube run test:roam` packs the package, installs it as Pi Roam does, and runs a real Pi Roam server and session worker against a stand-in for Tuist's API. To run the same cases against Tuist, sign in to that server and run:

```sh
TUIST_ROAM_LIVE=1 TUIST_URL=https://staging.tuist.dev TUIST_ACCOUNT_HANDLE=<account> \
  TUIST_TEST_PLATFORMS=linux,darwin aube run test:roam
```

The live run creates and deletes real sandboxes. It waits for a five-minute lifetime to end on each platform.

Requests about a command resume a paused sandbox, so the transport in `src/transport.ts` sends none once the daemon has ended.

The plugin has no activation signal of its own. Its commands go through the account API, which records the sandbox activation for the account, as for the other adapters.
