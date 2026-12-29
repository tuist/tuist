# Move your Gradle cache to Tuist

[Support for Develocity's free Build Cache Node ends on December 31, 2026](https://develocity.ai/releases/2026.4). Tuist hosts the remote cache your developers and CI share, and it is free to start. This guide accompanies the [switch page](/switch/develocity).

## What you get

- **A hosted cache.** Tuist runs the cache in the Americas, Europe and Asia Pacific, so there is no server to look after.
- **Usage-based pricing.** The free plan includes a monthly allowance of cache downloads and requests. Adding developers costs nothing by itself. See [pricing](/marketing-markdown/pricing) for allowances and rates.
- **Insights with the cache.** One Gradle plugin provides the cache, [build insights](/en/docs-markdown/guides/features/build-insights/gradle) and flaky test detection.
- **Android and iOS together.** Tuist caches Gradle and Xcode builds, so both teams can share one tool.

## Help with switching

- **Paying for Develocity?** Tuist is free until your contract ends, for up to 6 months. We agree on the price after that before you start.
- **On the Build Cache Node?** The first 10 teams to connect a project by January 31, 2027 get 3 months of Pro usage credit and a setup session with our engineers.

[Talk to us](https://cal.tuist.dev/team/tuist/tuist?overlayCalendar=true&utm_source=tuist.dev&utm_medium=referral&utm_campaign=cross-site&utm_content=agents-switch-develocity) to use either offer.

## How to move

1. [Install the Gradle plugin](/en/docs-markdown/guides/install-gradle-plugin), which requires Gradle 8.12.1 or later.
2. Follow the [Gradle cache guide](/en/docs-markdown/guides/features/cache/gradle-cache) to replace the `remote<HttpBuildCache>` block in `settings.gradle.kts`.
3. Turn Tuist on for some developers, some CI jobs or both. Gradle uses one remote cache per build, so everyone else can stay on the node while you compare.

The new cache starts empty and fills as your team and CI build.

## Will the Build Cache Node stop working on December 31?

We found no notice saying that running nodes will stop. Support ends that day, and Develocity 2027.1 will no longer include the node.

Related: [Tuist and Develocity compared](/marketing-markdown/compare/develocity), [Tuist Cache](/marketing-markdown/cache).
