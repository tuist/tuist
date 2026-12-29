---
title: "Tuist Registry: an open Swift Package Registry"
category: "product"
tags: ["product"] 
excerpt: "Tuist Registry is an open Swift Package Registry for fast SwiftPM resolution—no authentication required."
author: fortmarek
og_image_path: /marketing/images/blog/2025/11/26/opening-registry/og.png
highlighted: false
---

When we [released Tuist Registry in January](/blog/2025/01/22/announcing-tuist-registry), you had to create an account and sign in to download public Swift packages. We've removed both requirements.

Since launch, the registry has grown to serve almost 10,000 packages and more than 160,000 releases. Teams using the registry have seen disk space savings of up to 91% – from 6.6 GB down to 600 MB – and CI cache restore times dropping from 2 minutes to less than 20 seconds.

If you've used npm or CocoaPods, you're used to downloading public packages without signing in. Swift developers can now do the same. We still pull each package from its original repository, and the Swift CLI or Xcode checks the archive's checksum on download.

## Setting up the Tuist registry

**Updated December 2026.** You can resolve public packages without a Tuist account. [Install the CLI](https://tuist.dev/en/docs/guides/install-tuist) and run this from your project directory:

```sh
tuist registry setup
```

Commit the `registries.json` file that the command creates. For a Swift package, look in `.swiftpm/configuration/`. For a standalone Xcode project, look in `YourProject.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/configuration/`.

If your dependencies use Git URLs, there's a second piece to setup. Xcode stores [the preference to use registry equivalents](https://tuist.dev/en/docs/guides/features/package-registries/swift/xcode-project#resolving-source-control-packages) on each Mac. Run `tuist registry setup` once per Mac to set it. It applies to **all Xcode projects** on that machine. Xcode falls back to Git when it can't find a registry equivalent.

For a standalone Swift package, you can use SwiftPM directly instead. The first command sets the registry. The second tries it for dependencies declared by URL during this resolution:

```sh
swift package-registry set https://tuist.dev/api/registry/swift
swift package --replace-scm-with-registry resolve
```

## When should CI log in?

Start without credentials. Anonymous requests share a limit per IP address, so parallel jobs behind the same IP can hit the limit even when a single job succeeds. If you see HTTP 429 responses, check the [current limits and CI setup](https://tuist.dev/en/docs/guides/features/package-registries/swift/continuous-integration). For the higher limit, configure `TUIST_TOKEN` as a CI secret for your Tuist project and run this before resolving packages:

```sh
tuist registry login
```

If you configured the registry before November 2025, rerun `tuist registry setup` and commit the updated endpoint to use anonymous access.

## How we use the registry at Tuist

Once we removed the login requirement, we could [switch our own repository to Tuist Registry](https://github.com/tuist/tuist/pull/8712) without asking contributors to create an account to build Tuist.

Our next goal at launch was to let organizations publish internal packages to a private registry so they could resolve public and private dependencies the same way.

If you're hitting the request limit on CI, [tell us](mailto:contact@tuist.dev) how many jobs run in parallel and how many packages they resolve.
