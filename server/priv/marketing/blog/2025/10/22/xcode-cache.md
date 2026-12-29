---
title: "Speed up your builds with the remote Tuist cache for Xcode"
category: "product"
tags: ["xcode", "product"]
excerpt: "Learn how the Xcode compilation cache works and how Tuist shares it to cut build times in local and CI environments"
highlighted: true
og_image_path: /marketing/images/blog/2025/10/22/xcode-cache/og.jpg
author: fortmarek
---

[Swift](https://www.swift.org) is an amazing and modern programming language. It's also a language that's statically typed, allowing the compiler to highlight issues before an application is even run. And the earlier in the development process an issue is detected, the easier it typically is to fix. But statically typed languages come at a cost – and that is build time. Ever since the migration from Objective-C, this has been a sore point of the language. And while the compiler and the hardware have both improved over the years, they haven't been able to keep up with the pace of growth of Swift codebases. A problem more acute with the broader usage of AI agents, like [Codex](https://openai.com/codex/) or [Claude Code](https://www.claude.com/product/claude-code), leading to even more Swift code being written.

This sometimes leads to drastic choices being made by iOS engineering teams, such as moving to other build systems like [Bazel](https://bazel.build/) that has a great support for caching or completely abstracting away the platform with technologies like [React Native](https://reactnative.dev/). We've developed our own solution to help teams with their build times by leveraging generation to cache modules as `.xcframework`s. And we believe that, at the time of writing, the Tuist module cache is still the best solution for iOS teams looking to speed up their builds.

The [compilation cache introduced in Xcode 26](https://developer.apple.com/documentation/xcode-release-notes/xcode-26-release-notes#New-Features) lets Xcode reuse earlier compilations even after a clean build. Tuist lets your Mac reuse work that CI or a teammate has already done. You can keep your existing Xcode project.

<iframe title="Get started with the Tuist cache for Xcode" width="560" height="315" src="https://www.youtube-nocookie.com/embed/NT_-uWwsqMI" loading="lazy" referrerpolicy="strict-origin-when-cross-origin" allow="fullscreen" allowfullscreen style="display: block; width: 100%; height: auto; aspect-ratio: 16 / 9; border: 0;"></iframe>

### How is this different than derived data

You might be wondering how the new Xcode compilation cache is different than derived data. 

Build artifacts in the derived data directory are stored in a location-based structure. When Xcode builds your project, it places compiled objects, indexes, and intermediate build products in paths tied to your project's location and configuration. On the surface, this seems reasonable-put the outputs next to the inputs. But this seemingly simple design decision has created a cascade of problems as our development workflows have evolved.

Consider a typical scenario: you're working on a feature branch, building and testing locally. Your colleague in another time zone is working on a different feature. Your CI system is running builds for every pull request. All of you are compiling the same dependencies-maybe a large framework like [Alamofire](https://github.com/Alamofire/Alamofire) or a set of internal modules that rarely change. Yet each of you is doing this work independently, from scratch, because derived data can't safely share these artifacts.

Why not? The problems run deep:

**Non-deterministic builds**: The same source code compiled on different machines or in different locations can produce different artifacts. This isn't just theoretical-debug symbols contain absolute paths, frameworks reference their build location, and various metadata gets embedded during compilation. If you build on your MacBook Pro and I build on my Mac Studio, we get different bytes, even though the source code is identical. This makes caching across environments fragile at best and incorrect at worst.

**Path dependencies**: Artifacts often contain hardcoded absolute paths. Your framework compiled at `/Users/you/Projects/App` doesn't work when I try to use it at `/Users/me/Code/App`. These path references break when moved between machines or when the project is located in different directories. It's not just about where the framework is-it's about where it was built, where its dependencies were, where the SDK is installed. It's turtles all the way down.

**Coarse invalidation**: When something goes wrong-and something always eventually goes wrong-developers resort to deleting the entire derived data directory. Hours of compilation work, discarded in seconds, because there's no reliable way to determine which artifacts are still valid and which are corrupted or stale. We throw away the good with the bad because we can't tell them apart.

**Limited sharing**: These characteristics combine to make it nearly impossible to reliably share build artifacts across team members or between local development and CI environments. Some teams have tried-setting up shared network drives, syncing derived data directories, elaborate rsync scripts. These approaches are fragile and often cause more problems than they solve. The fundamental architecture just wasn't designed for this use case.

### Moving beyond derived data: Xcode compilation cache

Xcode can reuse a previous compilation when its inputs match, even if you've switched branches in the meantime. Like Bazel and [Gradle](https://gradle.com), Xcode uses a [key-value store](https://en.wikipedia.org/wiki/Key%E2%80%93value_database) for the action cache and [content-addressable storage](https://en.wikipedia.org/wiki/Content-addressable_storage) (CAS) for the outputs.

For each cacheable action, the build system computes a fingerprint of the inputs. It looks up that fingerprint in the action cache to find the digests of the outputs. If it can retrieve those outputs from CAS, it can skip the compilation.

This shift has taken Apple multiple years to execute – the first RFC to add support for caching using the content-addressable storage in the LLVM project (which the Swift build system builds upon) [was proposed in 2022](https://discourse.llvm.org/t/rfc-add-an-llvm-cas-library-and-experiment-with-fine-grained-caching-for-builds/59864). But since Xcode 26, you can enable the Xcode compilation cache by setting the `COMPILATION_CACHE_ENABLE_CACHING` to `YES` in your build settings or in the `xcodebuild` invocation and reap the benefits – at least locally.

### Sharing cache across environments

Say CI just built the commit you checked out on your Mac. If the inputs match, your Mac can reuse those compilation outputs. So can the next CI job.

You might wonder if you can cache the whole compilation cache across CI runs and then download the whole directory to your local machines – and while you _can_, this directory will be continuously growing and there's no direct way to tell which artifacts are still actively being used and which not.

Instead, the build system uses a [gRPC contract](https://github.com/swiftlang/llvm-project/tree/d7ed79de3369c94f62f25fb48fbfcfbf152ae350/llvm/lib/RemoteCachingService/RemoteCacheProto) to communicate with external services. Whenever the build system needs to look up a value in the key-value store or the content-addressable storage, if it's not found in the local compilation cache, it will connect to the remote service, if available, and attempt to retrieve the missing data from there. Similarly, when storing new artifacts, the build system will store them both in locally and remotely.

### Set up remote caching in an existing Xcode project

**Updated December 2026.** The launch video shows the original setup. Current versions of Tuist share one cache proxy across projects on a Mac, so use the settings your CLI prints.

1. [Install the Tuist CLI](https://tuist.dev/en/docs/guides/install-tuist) and sign in with `tuist auth login`. If you don't have a `Tuist.swift` with your project's `fullHandle`, run `tuist init` in the project directory.
2. Select the Xcode version you'll build with. Wait for any builds on the Mac to finish, then run `tuist setup cache`. This starts the local proxy. It doesn't edit your project.
3. Copy the [printed settings](https://tuist.dev/en/docs/guides/features/cache/xcode-cache#configure-xcode-build-settings) into your project's Build Settings or `.xcconfig`. Keep `$(inherited)` in `OTHER_SWIFT_FLAGS` so you don't lose existing flags.
4. On CI, [authenticate and run setup](https://tuist.dev/en/docs/guides/features/cache/xcode-cache#continuous-integration) after selecting Xcode in each job.

### Did the second build use the remote cache?

Build a commit on CI with uploads enabled. Once uploads finish, build the same commit on another Mac with the same Xcode version, scheme, configuration and destination. Open the second build in [Build Insights](https://tuist.dev/en/docs/guides/features/build-insights/xcode) and compare local and remote hits. A faster second build on the same Mac can come entirely from its local store.

For example, one of our Tuist builds recorded 220 cacheable tasks, 125 local hits and 8 remote hits. Only those 8 tell us that the build reused work from the remote cache. To measure time saved, compare build durations under the same conditions. A hit on a small file counts just as much as a hit on a file that takes seconds to compile.

### The Xcode compilation cache in the real world

We compared local and remote caching on these projects:

- [Pocket Casts](https://github.com/Automattic/pocket-casts-ios/)
- [Wikipedia](https://github.com/wikipedia/wikipedia-ios)
- [Tuist CLI](https://github.com/tuist/tuist)

**Note:** The following benchmarks were conducted on [Namespace](https://namespace.so/) M4 Pro runners on 20th and 21st October 2025 using Xcode 26.0.1. All benchmark results are available in our [cache-benchmark](https://github.com/tuist/cache-benchmark) repository.

Here's what we've found:

<img alt="Benchmark compilation cache results" src="/marketing/images/blog/2025/10/22/xcode-cache/benchmark.png">

For Wikipedia, the build time was reduced by 24% when using the local cache (simulating clean builds with local compilation cache already populated) and by 18% when using the remote cache (simulating clean builds with remote, not local, compilation cache already populated). For Pocket Casts, the build times were reduced by 36% for the local cache and by 20% for the remote cache.

We've observed the biggest improvement in build times for Tuist CLI, where the build time was reduced by 77% when using the local cache and by 53% when using the remote cache. Why is the cache so much faster against the Tuist CLI project? We'll need to talk about the current state of the cache.

### Not everything is cacheable (yet)

When we ran these benchmarks with Xcode 26.0.1, Xcode still had to compute the build graph and compile parts of Swift packages. To see how package integration affected the results, we built Mastodon twice: once with the default SwiftPM integration and once with Tuist generating the dependencies as Xcode projects.

<img alt="Benchmark compilation cache results" src="/marketing/images/blog/2025/10/22/xcode-cache/mastodon-benchmark.png">

Whereas building Mastodon with the local cache and the remote cache with the default SwiftPM integration improved the build by 19% and 30%, respectively, the improvements were 55% and 69% for the Mastodon project generated with Tuist.

Those numbers describe the projects and toolchain we tested in 2025. Check which tasks take the most time in your own build before changing how you integrate dependencies.

### Latency is key

Apart from a difference between generated and non-generated projects, you might have also noticed that the remote cache is typically slower than the local cache – and that will always be the case as file operations are faster than going over the network–because physics. The build system is making thousands or tens of thousands of requests per build and each request has a cost associated with it.

This is why we're investing heavily in our edge infrastructure to minimize that cost and serve the cache requests at the minimum latency. We're also exploring the possibility of pushing the edge concept into our customers' offices-deploying cache nodes on local networks to improve the latency even further. And we expect that Apple will invest more into optimizing the distributed cache, such as by computing which artifacts will be needed during the build earlier and prefetching them.

### The power of module-based caching 

While Apple continues to invest into the build caching, we've already iterated on [module-based binary caching](https://tuist.dev/en/docs/guides/features/cache) over the years and based on our [benchmarks](https://github.com/tuist/cache-benchmark), our approach currently **outperforms** the remote cache – achieving better or similar build times (including generation and fetching of binaries) as the _local_ compilation cache. Instead of caching individual compilation units, we cache entire frameworks and libraries, pre-fetch them before generating the project and then letting the build system compile only what has changed. This also has the side effect that Xcode projects are leaner and Xcode is faster.

You can use both caches in the same build. Tuist can fetch an unchanged framework before generating the project. For a framework you've edited, Xcode can still reuse individual compilations whose inputs haven't changed.

### Looking ahead

We offered remote caching for free at launch. Check [current pricing](https://tuist.dev/pricing) before rolling it out to your team. The [Xcode cache guide](https://tuist.dev/en/docs/guides/features/cache/xcode-cache) covers upload policies and troubleshooting.

And if you have any questions or feedback, reach out to us [in our  community forum](https://community.tuist.dev/), [Slack](https://slack.tuist.dev/) or send me a mail directly at [marek@tuist.dev](mailto:marek@tuist.dev).
