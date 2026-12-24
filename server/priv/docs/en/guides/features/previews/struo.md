---
{
  "title": "Struo previews",
  "titleTemplate": ":title · Previews · Tuist",
  "description": "Publish Android, Apple simulator, and macOS application previews through Struo's native Tuist provider."
}
---
# Struo previews {#struo-previews}

<a id="once-previews"></a>

[Struo](https://struo.run/docs/guide/infrastructure/tuist?utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=docs-previews#publish-application-previews) can publish application artifacts to Tuist so teammates can try a build without rebuilding it locally. Use [Struo 4.4.0](https://github.com/tuist/struo/releases/tag/4.4.0) or later and a Tuist server with the artifact receiver.

## Configure the destination

Complete <.localized_link href="/guides/get-started/struo-project">Get started with Struo</.localized_link>, then add the artifact binding in the workspace's `struo.star`. Reuse the provider if it is already configured for caching, and add `artifacts` to your existing `use_infrastructure` call, since Struo accepts only one:

```python
infrastructure(
    name = "tuist",
    kind = "tuist",
    account = "acme",
    project = "app",
)

use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
)
```

```bash
struo auth login --provider tuist
struo artifact publish MyApplication --track review
```

The receiver retains the complete set, member manifests, and payloads, including unknown interfaces. Supported native interfaces are projected asynchronously into previews using the project's default visibility, access, and distribution. Generic artifact contents stay private, even in public projects. A receipt confirms artifact storage, not completion of preview processing; its URL opens the project's previews list.

## Eligible applications

Apple projection accepts `dev.struo.apple-install.v2` metadata for ad-hoc signed macOS and simulator applications exported on macOS. Physical-device applications are not eligible. Android projection accepts `dev.struo.android-install.v1` metadata with a verified signature. Struo approves automatic publication only for debug-signed, non-instrumentation APKs. Unknown interfaces remain downloadable as artifacts without creating previews. Android installation links preserve an `.apk` filename even though payloads are stored under content digests.

## Opt in to publication after builds

List the applications in the same `use_infrastructure` call:

```python
use_infrastructure(
    cache = {"provider": "tuist"},
    artifacts = {"provider": "tuist"},
    publish_on_build = ["MyApplication"],
)
```

```bash
struo artifact publish MyApplication --allow-on-build
struo build MyApplication
```

All requested builds must succeed. Automatic publication also requires producer approval of the entire closure and local authorization for this machine, workspace, exact endpoint, target, and stable Tuist project destination. Without policy or authorization there are no artifact-publication network requests. Ordinary Struo builds remain free of implicit publication side effects.

Replaying the same retained publication verifies the remote receipt and avoids another upload. This differs from the duplicate-build behavior of `tuist share`.

## Retention

Artifact publications expire after 30 days on hosted Tuist. Self-hosted instances use `TUIST_APP_PREVIEW_RETENTION_DAYS`; leaving it unset disables expiry for this family. Expired records remain as tombstones and cannot be reactivated by replaying the same intent. Existing `tuist share` signing, visibility, and distribution workflows remain unchanged.

See <.localized_link href="/guides/features/previews#run-a-preview">Run a preview</.localized_link> for running published builds, access, tracks, and README badges.

## Apple previews

For eligible Apple simulator and macOS previews, see the <.localized_link href="/guides/features/previews/run/macos">Tuist macOS companion app instructions</.localized_link>. Physical-device applications remain ineligible for Struo publication.
