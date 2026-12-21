---
title: "What if Pi were all you needed to build Apple apps?"
category: "product"
tags: ["product", "sandboxes", "ai", "pi", "macos", "linux", "xcode"]
excerpt: "With our Pi plugin, @tuist/pi-sandbox, Pi runs on your machine and its tools run on a Mac with Xcode, so you can build and test iOS apps without a Mac on your desk."
author: pepicrft
cta_title: "Build your Apple apps from anywhere."
live: true
---

For a long time, the editor was where you built software. You wrote the code there, and the editor answered back with completions, errors, and jumps to definitions. Language servers produce those answers, and a language server only feels good when it replies in milliseconds. So if you wanted your code and your builds on a different machine from the one in front of you, you needed very low latency between the two. Google and Meta built that, with editors based on VS Code that talk to machines in their own data centers, but most teams couldn't.

With a coding agent, you ask for a change, and the agent writes it, builds it, and tells you how it went. A few hundred milliseconds of latency don't matter when the work takes minutes, and you don't have to read every line to steer it. That makes room for places where an editor never worked well, like your phone.

So you can split the work in two again: an interface where you steer, and compute where the code gets written, built, and tested. Shopify's engineers call this [decoupling the brain from the hands](https://shopify.engineering/under-the-river). River, their agent, takes requests in Slack and runs on Linux, and when their mobile team asked it to work on the iOS app, Shopify built [Remote Dev](https://shopify.engineering/remote-dev) so it could build and test on Macs. [Amp](https://ampcode.com) runs its agents in cloud sandboxes it calls [orbs](https://ampcode.com/docs/orbs).

We've been building toward the same split. We packaged compute from the Apple silicon Macs where Tuist runs CI as [Tuist Sandboxes](/blog/2026/12/08/sandboxes-for-every-coding-agent), the first of several primitives we're building on it. Then we asked ourselves how developers could try the split in the tools they already use, and Pi came to mind first.

[Pi](https://github.com/earendil-works/pi) is a harness a lot of developers love. They use it every day because they can shape it to the way they work: they write plugins for it and install the ones other people wrote. Pi was one of the first harnesses to hint at how malleable software might look when you can ask an agent to change the software itself. Shopify uses it a lot too: David Cortés [built pi-autoresearch by asking Pi to write the extension](https://shopify.engineering/autoresearch), and a headless Pi agent runs on [their internal agent platform](https://shopify.engineering/under-the-river).

So we built [`@tuist/pi-sandbox`](https://www.npmjs.com/package/@tuist/pi-sandbox), our Pi plugin. Pi keeps running on your machine, the conversation and your model credentials stay there, and its tools run in a Tuist sandbox: a Mac when you're building for Apple platforms, or a Linux machine for everything else.

## Getting started

You need Pi 1.9 and Node.js 22.19 or later. Install the package once:

```bash
pi install npm:@tuist/pi-sandbox
```

Then start Pi and sign in to Tuist:

```bash
pi --tuist-login
```

Pi shows a code that you approve in the browser. It shares the session with the Tuist CLI, so if you already ran `tuist auth login`, you can leave out `--tuist-login`. If you're in more than one Tuist account, Pi asks you which one to use.

In the session, run `/tuist-sandbox` and pick macOS. From that point, Pi's `bash`, `read`, `write`, and `edit` tools and its `!` and `!!` shell commands run on the Mac. To skip the picker, start Pi with `--tuist-sandbox macos`. The plugin doesn't pass your environment variables to the sandbox.

## Building an iOS app with Pi

<iframe title="Build iOS apps with Pi and Tuist Sandboxes" width="560" height="315" src="https://www.youtube-nocookie.com/embed/wo7ao8woM2M" loading="lazy" referrerpolicy="strict-origin-when-cross-origin" allow="fullscreen" allowfullscreen style="display: block; width: 100%; height: auto; aspect-ratio: 16 / 9; border: 0;"></iframe>

The Mac comes with Xcode, so Pi can run `xcodebuild`, boot a simulator and run your tests there. The plugin also gives the agent tools to use the simulator: it can launch your app, tap, swipe, type, read the accessibility tree, and take screenshots. The screenshots reach the model as images, so the agent can check what it built.

If your terminal supports the Kitty graphics protocol, like Ghostty, kitty, or WezTerm do, the simulator shows up live next to the conversation once it boots, and you can watch the agent test your app. Click the view to use the simulator yourself, and press Esc to go back to Pi. `/sim` opens it at any time, and `/sim close` hides it.

Your local checkout isn't on the Mac. Ask Pi to clone the repository there, or attach to a sandbox that already has it.

## A Mac for each session

The sandbox belongs to the Pi session. If you quit Pi and come back with `pi --continue` or `/resume`, it connects to the same Mac with the files you left there, though you'll have to start things like the simulator again. Pi pauses the Mac when you quit instead of deleting it, and `/tuist-sandbox` can also attach to a sandbox you already have.

Since every session gets its own sandbox, you can open four of them to try four fixes for a flaky test, and none of the builds wait on each other or on your laptop. And because Pi itself only sends your messages and shows the answers, it can run in tmux on a small Linux server that you SSH into from your phone. Ask it to fix a bug on the train, and if the signal drops for a minute, the build keeps going on the Mac.

## Pi Durable too

[Pi Durable](https://earendil.com/posts/pi-durable) is Earendil's harness for building your own agents on Pi. It keeps each conversation and its tool calls, so a worker can restart and continue where it stopped. Tobi Lütke, Shopify's CEO, [called it](https://x.com/tobi/status/2121672291511640297) "the posix of agent programming".

If you're building on Pi Durable, the same package works there. Create a sandbox and hand its environment to the harness, and the coding tools of every conversation run on the Mac:

```ts
import { createTuistPiSandbox } from "@tuist/pi-sandbox"

const sandbox = await createTuistPiSandbox({ platform: "darwin" })

const harness = await Harness.open(storage, {
  models,
  registry,
  env: () => sandbox.env,
}, BACKGROUND_CONTEXT)
```

Save the sandbox's ID with the conversation, and after a restart, `resumeTuistPiSandbox` connects your worker to the same files. For a worker, use an account token with the `account:sandboxes:write` scope instead of signing in.

## Try it

Sign up at [tuist.dev](https://tuist.dev), install the plugin, and ask Pi to build your app. The [Pi guide](https://tuist.dev/en/docs/guides/features/sandboxes/pi) has the rest, including the full Pi Durable setup and how to keep other Pi extensions from running on your machine.

We'd love to see what you build with it. Tell us on [X](https://x.com/tuistdev) or [LinkedIn](https://www.linkedin.com/company/tuistio), or email us at [contact@tuist.dev](mailto:contact@tuist.dev).
