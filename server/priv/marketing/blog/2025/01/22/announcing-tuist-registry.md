---
title: "Announcing Tuist Registry."
category: "product"
tags: ["Announcement", "Registry"]
excerpt: "How Tuist Registry lets SwiftPM download the package version you need without cloning the repository, and how to set it up without an account."
og_image_path: /marketing/images/blog/2025/01/22/announcing-tuist-registry/og.jpg
author: fortmarek
highlighted: true
---

![Tuist Registry illustration](/marketing/images/blog/2025/01/22/announcing-tuist-registry/registry-illustration.png)

> **December 2026 update:** We [opened the registry](/blog/2025/11/26/opening-registry) in November 2025. You can skip the account and login steps in the launch video. The setup instructions below reflect that change.

On a clean CI runner, SwiftPM can spend minutes cloning repositories just to check out one version of each package. With Tuist Registry, SwiftPM downloads a source archive for each version it needs. That saves disk space and cuts the time you spend waiting for dependencies, both locally and on CI.

We built Tuist Registry on the [Swift Package Registry](https://github.com/swiftlang/swift-package-manager/blob/main/Documentation/PackageRegistry/PackageRegistryUsage.md) standard. We mirror packages listed in the [Swift Package Index](https://swiftpackageindex.com/) and distribute their archives around the world.

If you prefer to watch a video to learn more about the Tuist Registry, you can watch the following Tuist Registry walkthrough video:
<iframe title="Tuist Registry Walkthrough" width="560" height="315" src="https://www.youtube-nocookie.com/embed/sLQuWEvAdCg" loading="lazy" referrerpolicy="strict-origin-when-cross-origin" allow="fullscreen" allowfullscreen style="display: block; width: 100%; height: auto; aspect-ratio: 16 / 9; border: 0;"></iframe>

## Swift Package Registry

The Swift Package Manager has become the de-facto standard for managing dependencies in Swift projects. However, unlike some other package managers like [Cocoapods](https://cocoapods.org/) or [npm](https://www.npmjs.com/), SwiftPM does not have a central registry for packages. Instead, it relies on the package's source repository to host the package. While it does mean there's no need for a central authority for publishing and downloading packages, it also means there are some inefficiencies in how packages are resolved.

When you add a package to your project, SwiftPM needs to do a deep clone of _any_ Swift package you want to use. This can take a long time to download and consume a lot of disk space, especially for projects with large git history. For example, a well-known app that moved to the registry reported that the disk space consumed by the registry resolution was **91 % smaller** – going from 6.6 GB to 600 MB. The time to restore and save the cached dependencies on the CI, something done on every run, dropped accordingly from 2 minutes to just 20 s. 

Apart from the performance and efficiency improvements, depending on the Git history and tags can lead to non-deterministic builds and potential security issues since the Git history is not immutable.

Luckily, SwiftPM now has the capability to centralize the resolution of packages thanks to [the Package Registry Service evolution proposal SE-0292](https://github.com/swiftlang/swift-evolution/blob/main/proposals/0292-package-registry-service.md), which aims at addressing the following challenges:

- **Reproducibility**: A version tag in the Git repository for a dependency can be reassigned to another commit at any time. This can cause a project to produce different build results depending on when it was built.
- **Availability**: The Git repository for a dependency can be moved or deleted, which can cause subsequent builds to fail.
- **Efficiency**: Cloning the Git repository for a dependency downloads all versions of a package when only one is used at a time.
- **Speed**: Cloning a Git repository for a dependency can be slow if it has a large history. Also, cloning a Git repository is expensive for both the server and client, and may be significantly slower than downloading the same content using HTTP through a content delivery network (CDN).

While the registry has been used by some to allow organizations to distribute private packages through their internal registry, the usage to improve efficiency and developers' productivity remained unexplored until today.

## Security

Here's where the source comes from and how SwiftPM checks the download:

- We only sync packages available in the [Swift Package Index](https://swiftpackageindex.com/).
- Sources are always pulled directly from the original package repository.
- The `swift` CLI always verifies the downloaded package source archive checksums against the checksums provided by the registry.

Since launch, Tuist has completed a SOC 2 Type II audit. See our [security page](https://tuist.dev/security) or [contact us](mailto:contact@tuist.dev) with questions about how we handle packages.

## Get started

You can keep your existing Xcode project or Swift package. [Install the Tuist CLI](https://tuist.dev/en/docs/guides/install-tuist) and run this from the project directory:

```bash
tuist registry setup
```

Commit the generated `registries.json`. In Xcode, open **Package Dependencies**, click **+** and search for a package. Look for `tuist.dev` in the top right corner:

![Adding package with the Tuist Registry](/marketing/images/blog/2025/01/22/announcing-tuist-registry/registry-add-package.png)

Already have dependencies declared by URL? Follow the [resolution instructions for your project](https://tuist.dev/en/docs/guides/features/package-registries/swift#resolving-dependencies). On CI, start without credentials. Only use `tuist registry login` if you need the [higher request limit](https://tuist.dev/en/docs/guides/features/package-registries/swift/continuous-integration).

## Building a low-latency registry for open source packages

We implemented an API that complies with the specification to serve releases of all the packages listed at [Swift Package Index](https://swiftpackageindex.com/), the default directory of community packages. Unlike decentralized resolution, developers get just the source code of every package version and do so from a global storage network that serves them with as minimum latency as possible. At the time of writing, we serve around 8.4K packages and 130k releases – and that number is growing every day.

When implementing the Tuist Registry, there were a couple of bugs that we found in the SwiftPM registry implementation. To fix these for anyone using the Swift Package Registry, we submitted the following PRs:
- [Fix resolve failing when package from registry is referenced by name](https://github.com/swiftlang/swift-package-manager/pull/8166)
- [Fix registry resolution of major alternate package manifests](https://github.com/swiftlang/swift-package-manager/pull/8188)
- [Fix registry package swizzling when package name casing differs](https://github.com/swiftlang/swift-package-manager/pull/8194)

All of these PRs have been merged and should be available as part of the next Swift 6.1 release. However, until then, we have fixed these issues in the `Package.swift` manifests when uploading a package to our registry. We plan to remove these workarounds when Swift 6.1 is used by the majority of the community.

We also [proposed fetching packages in parallel](https://github.com/swiftlang/swift-package-manager/pull/8220). At the time, we estimated this could make clean resolution up to twice as fast, including for teams that fetch packages from source control.

## Love letter to the community

We could build this registry because the Swift Package Index community had already done the work of cataloguing packages and the SwiftPM contributors had defined how to distribute them. Thank you to everyone who worked on both projects.

If a package resolves through Git but fails through the registry, please share the package name and version on our [community forum](https://community.tuist.dev/) or [GitHub](https://github.com/tuist/tuist).
