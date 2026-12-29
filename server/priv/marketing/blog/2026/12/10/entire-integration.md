---
title: "Tuist on Entire: insights and runners for your Trails"
category: "product"
tags: ["product", "integrations", "entire", "insights", "runners", "agents"]
excerpt: "Tuist now publishes build, test, bundle, and preview insights on Entire Trails, so the people and agents reviewing a change see what it did to your builds and tests. Through Buildkite, the builds behind those Trails can also run on Tuist Runners."
author: pepicrft
cta_title: "Bring fast builds and their insights to every Trail."
---

Coding agents check their work the same way we do: they compile the project and run the tests. Every loop an agent goes through pays for a build and a test run, so the build graph and the test suite end up setting the pace of the work. When the graph lets the build system reuse what it already did, and the tests run fast and fail only when something is broken, each loop gets cheaper and its result becomes something you can trust.

Keeping a project in that shape takes ongoing attention. Builds get slower one dependency at a time, a test starts failing now and then, the app bundle keeps growing, and nobody notices until it hurts. Tuist already collects build and test data from your local and CI runs and points out what is hurting the health of a project. We think those signals belong where developers spend their time, and more and more of that time goes into reviewing work that agents did.

When we saw what [Entire](https://entire.com) is building, and Trails in particular, Tuist felt like a natural fit. So we built the integration. Tuist now publishes build, test, bundle, and preview insights on Entire Trails, next to our [GitHub](/en/docs/guides/integrations/gitforge/github) and [Cursor Origin](/en/docs/guides/integrations/gitforge/origin) integrations. And through Buildkite, the builds and tests behind those Trails can run on Tuist Runners.

## Why Entire

We're curious about where code collaboration goes now that agents write a growing share of the code. A lot of people expect the pull request to disappear or turn into something else, and Trails is one of the first concrete proposals for what that could look like. We liked the idea and wanted to support the effort.

We're also big fans of the work [Thomas Dohmke](https://ashtom.github.io/) and the Entire team are doing. Many of us in the mobile world first came across Thomas through HockeyApp, long before he ran GitHub. When a team with that history proposes a new way to review code, we want Tuist's data to be there and help those Trails thrive.

## What a Trail is

You probably know pull requests from GitHub or merge requests from GitLab. You push a branch, open a request against the main branch, and reviewers and CI look at it before it merges. A [Trail](https://docs.entire.com/guides/trails/overview) is Entire's take on that idea for agentic coding.

A Trail can start before any code exists, as a bug report or a feature request with its intended outcome. As the work happens, you link branches to it, and the Trail collects their commits, the agent sessions that produced them, and the review that follows. One Trail can span several repositories, so changes that belong together stay together.

Review on a Trail happens in loops. Each time you push, Entire runs review agents that score the change and report findings, and you can send your coding agent back to address them until the scores settle. Gates hold the merge requirements, such as approvals, an up-to-date branch, or passing CI checks.

## How Tuist shows up on a Trail

Tuist adds its own gate, findings, and a summary comment to each open Trail.

![An Entire Trail with the Tuist gate passing and a Tuist finding that lists a flaky test case with its module and suite](/marketing/images/changelog/2026.11.13-entire-trails.webp)

The Tuist gate appears under **Gates** with the run report and a link to the project on Tuist. Failed and flaky tests appear as findings, each linking to its test case on Tuist so you or your agent can see its history before deciding what to do. Tuist also keeps one summary comment per Trail and edits it as new results arrive, so the conversation doesn't fill up with a comment per upload.

What the report contains depends on what you upload. Tuist reports test results from [Xcode](/en/docs/guides/features/test-insights/xcode), [Gradle](/en/docs/guides/features/test-insights/gradle), [Bazel](/en/docs/guides/features/test-insights/bazel), [Elixir](/en/docs/guides/features/test-insights/elixir), [Rust](/en/docs/guides/features/test-insights/rust), and [Struo](/en/docs/guides/features/test-insights/struo) projects, builds from [Xcode](/en/docs/guides/features/build-insights/xcode) and [Gradle](/en/docs/guides/features/build-insights/gradle), and the [bundle sizes](/en/docs/guides/features/bundle-insights) and [previews](/en/docs/guides/features/previews) of the iOS and Android apps you build. If your project uses any of these and you connect it to Entire, the reports show up on your Trails.

The insights don't depend on where your builds run. Your pipelines keep running where they do today with the Tuist commands you already use, without Entire-specific flags. Tuist matches the results they upload to the Trail's latest commit, so the report always describes the code under review, and findings that a newer report no longer contains get resolved. A project can keep its GitHub connection at the same time, which helps if your Entire repository mirrors one on GitHub.

The gate never blocks a merge, even when it has findings. A single upload can't tell Tuist whether all your CI jobs have finished, so keep your CI provider's required checks for pass or fail.

## Getting started

An administrator of your Tuist account sets up the integration:

1. Open your account's **Settings → Integrations**, choose **Install Entire plugin** in the Entire card, and pick the Entire project and repositories to share with Tuist.
2. Back in Tuist, choose **Add new project connection** and connect a Tuist project to an Entire repository.
3. Keep uploading results from CI as you do today.

The [Entire integration guide](/en/docs/guides/integrations/gitforge/entire) covers the details, including the permissions and how to [configure a self-hosted Tuist server](/en/docs/guides/server/self-host/server#platform-entire).

## Run your Trail's builds on Tuist Runners

Entire doesn't run CI itself. It hands builds to orchestrators such as [Buildkite](https://buildkite.com), which runs them on agents and reports the result to the Trail's gates. Buildkite doesn't mind where those agents run, and [Tuist Runners](/en/docs/guides/features/runners) already take jobs from Buildkite. So a team on Entire can let Buildkite orchestrate its pipelines while Tuist Runners do the work, next to the same cache its developers and agents already use.

To set it up, connect your Entire project to Buildkite, connect your Buildkite cluster to Tuist, and point your pipeline's steps at a Tuist queue such as `tuist-linux`. From then on, every push to a Trail runs on Tuist Runners, and the build shows up under **Gates** next to Tuist's own gate and findings. [Buildkite's Entire guide](https://buildkite.com/docs/pipelines/source-control/entire) and our [Buildkite runner guide](/en/docs/guides/features/runners/ci-providers/buildkite) walk through each step. macOS queues come next: Buildkite's Entire plugin installs the Git helper that checks out Entire repositories on Linux only, so we're adding it to our macOS image.

We built Tuist Runners for build and test workloads. Each macOS and Linux runner sits next to a Tuist cache node, so builds fetch cached modules and Xcode and Gradle artifacts over a local network instead of the public internet. Linux runners come with hardware virtualization for Android emulators, and every job appears in Tuist with its logs, steps, and machine metrics, so you can see where a slow build spends its time. [RunnersBench](https://runnersbench.com/), an independent benchmark that runs the same CI job across providers every week, backs this up. When you rank its 10 macOS runners on what a team pays for every job, which is how long the job waits for a machine, how long it runs, and what it costs, [Tuist comes out on top](https://runnersbench.com/?pick=ci_job%2Cci_cost%2Cqueue#macos):

![RunnersBench's macOS leaderboard for CI job time, cost per CI job, and queue time, with Tuist first at a score of 89, ahead of Instabox at 77 and Groundbox at 76](/marketing/images/blog/2026/12/10/entire-integration/runnersbench-macos-leaderboard.webp)

The same machines run [Tuist Sandboxes](/en/docs/guides/features/sandboxes), where coding agents run their own builds. The [launch post](/blog/2026/11/04/runners) tells the story of how we built them.

## What's next

Running Trail builds on Tuist Runners through Buildkite is a first step. We aren't a CI orchestrator, but we already have most of what one needs: machines next to our cache, and a record of what happens in every build and test. We're exploring ways to bring more of that to Entire directly, and we want to land on one that gives teams something they can't get anywhere else. Seeing how teams end up working with Trails will help us pick it.

If you try the integration, we'd love to hear how it fits into your Trails and what you'd like to see on them next.
