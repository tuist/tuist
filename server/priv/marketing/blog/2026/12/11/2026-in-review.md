---
title: "Tuist in 2026: Beyond Xcode, down to bare metal"
category: "product"
tags: ["product"]
excerpt: "How Tuist expanded beyond Xcode to Gradle, Bazel, Rust, and Mix, built its own Mac runner fleet in Berlin, and changed how a small team ships software."
author: pepicrft
---

It's almost the end of the year, so I thought I'd sit down and share how 2026 went for Tuist. Around this time last year, [I wrote](/blog/2025/12/24/wrapped) about bringing Tuist to Android and taking more control over where builds run. We didn't know exactly where either idea would take us. A year later, **Android was the first of several steps beyond Xcode**, and taking more control turned out to mean [buying Mac minis and putting them in a rack in Berlin](/blog/2026/11/04/runners).

What got less attention in last year's post was how much our own work would change. This was the year we got truly AI-pilled and moved our development work into remote environments. We started the year with four people, and we're still four. We're proud of how much more we can do together, and of how often that came from someone on the team trying their hand at something outside their usual role.

## The Tuist team and how we want to grow

![The four of us on a mountain road above Tavertet at sunset](/marketing/images/blog/2026/09/12/tavertet/group.jpg)

One of our favorite examples of how the team changed this year is [Asmit](https://www.linkedin.com/in/asmitbm/). He joined us as a product designer, and now he's helping us figure out how to show more people what they can do with Tuist. Interface design is still part of that. This year he also built his own tools to make videos. In 2027, we'll all get involved in experimenting with video and figuring out which stories are worth telling that way.

We want more of that at Tuist. If someone spots an opportunity, we'd rather give them the context and support to do something about it than tell them it belongs to another role. That's one reason we spent so much of the year bringing our operations together in [Atlas](/blog/2026/05/29/inside-atlas). We can get at most of that information without opening the Atlas interface. More importantly, we can see how a customer conversation, their use of Tuist, and the work we're doing for them fit together. It's easier to make a call yourself when you can see why it matters to the business.

**We also plan to grow the team in 2027**, and we're going about it a little differently. Rather than starting with a list of specialists to hire, we're looking for people whose energy and creativity might take Tuist somewhere we haven't thought of yet. We want to give them the same room to follow an idea that Asmit had with video, and see what we can bring to developer tools that wouldn't have occurred to the four of us on our own.

We needed a bit more room in the literal sense, too. We moved into a new office this year. We do a lot of infrastructure design now, and we like to build small versions of those designs in the office before we take them to the data center. Having space to set things up, wire them together, and see what actually works was something we'd needed for a while.

## How we build Tuist in remote sandboxes

A year ago, we were skeptical about developing remotely. Now we can't imagine going back. We used to care a lot about choosing our own harness. These days, what matters is that we can close the laptop we started a session on, come back to it elsewhere, or hand it to someone else on the team without making them piece together what happened from Slack and a pull request.

Most of that collaboration now happens in [Amp](https://ampcode.com/) threads. We talk through an idea, try it out, and look at the result together. **Once we agree it's ready, we push straight to `main`.** That only works if we trust our [delivery pipeline](https://github.com/tuist/tuist/blob/main/.github/workflows/server-production-deployment.yml), and we've spent a lot of time this year earning that trust. We need to keep investing in it so that anyone on the team can ship a change with confidence, without waiting days for it to reach a customer.

For much of this work, the thread takes the place of a separate ticket. We still say no to ideas. But when we agree something is worth doing, it often ships within hours or days. Customers get a quicker answer and can see what came of their feedback instead of wondering where it went. Is that what it means to be AI-pilled? If so, yeah, we are. What we care about is that a good idea can come from any of the four of us, and the person who has it can help build it.

GitHub still hosts our code, and GitHub Actions still runs our CI/CD. We just spend much less time in the GitHub interface. We could replace it someday, which would have sounded strange to us a year ago, but it's not a priority. We use Slack less, too, now that most conversations about the work happen in the thread where we're doing it.

The best part is that those Amp sessions run in [Tuist sandboxes](https://tuist.dev/en/docs/guides/features/sandboxes/amp). **We use Tuist to build Tuist**, and when something about the setup gets in our way, we feel it ourselves.

We run the company on Amp, too. Atlas acts as a headless state manager: it keeps track of things like customer conversations and account activity, with a thin layer of business logic for the rules we want to apply consistently. We work with that information from Amp, and the sessions run on our own compute.

It's hard to say what this will look like a year from now. But most of the day-to-day work of running the company is mechanical, and a lot of it can be automated. We expect more workflows to start when something worth acting on shows up, without one of us having to sift through alerts to spot it. By the time the workflow brings us in, it should have done the routine work and given us enough context to make the call. Of all the frameworks we're seeing, [Swamp](https://swamp.club/) is one we're keeping an eye on.

## Kubernetes, the Berlin Mac rack, and build cache latency

For a long time, we wanted to build the infrastructure that Tuist runs on. If customers paid us to run builds, serve cache artifacts, and spin up environments, we could keep the software open and build a business around operating it well. AI made that bet feel even better: code got cheaper to write and easier to reproduce, whether it was open source or not.

Managed platforms had let us focus on shipping the product, but a global build cache, CI runners, and ready-to-use sandboxes needed a foundation we could shape ourselves. Kubernetes used to intimidate us. It's still complex, but agents made it easier to learn the parts we needed as we went. The surprise was how useful the same APIs were once things were running: we could ask an agent to inspect what the cluster was actually doing, without waiting for a hosting provider to expose the right detail. Kubernetes now gives us a common way to manage everything from our Elixir application to the Mac fleet that runs jobs and sandboxes. Where it didn't reach, we wrote controllers of our own, like the one that reconciles configuration in Cloudflare.

We bought Mac minis and installed them in a data center in Berlin. **Owning the rack and designing its network let us put three things close together:** the sandboxes where people and agents make changes, the machines that build and test those changes, and the cache nodes that let them skip work that's already been done. A build can run in the sandbox itself or send tasks to nearby workers through remote execution. In either case, it's easy to focus on the cache hit rate and overlook how long each hit takes. When a build needs thousands of small artifacts, even short round trips add up, especially when one lookup has to finish before the next can start. We went deeper into this in [The Physics of Build Systems](/blog/2026/08/25/the-physics-of-build-systems).

![On Berlin rack install day, a teammate stands by the open trunk with a blue IKEA bag on the ground. Beside it, a Mac mini sits on a stack of boxes inside the rack.](/marketing/images/blog/2026/11/04/runners/getting-the-rack-started.jpg)

When you push a commit, the wait starts before the build does. That's why we looked at more than CI job time on [RunnersBench](https://runnersbench.com/#macos). **Tuist ranked first overall across all metrics that every macOS runner reported.** A few months earlier we were hauling hardware into a data center and figuring out how to wire it all up. Seeing those machines at the top of the leaderboard was a good reminder of what a small team can learn by doing the work.

![RunnersBench macOS leaderboard across metrics reported by all nine runners: Tuist ranks first overall with a score of 86 out of 100, a CI job time of 31.6 seconds, and a queue time of 7 seconds.](/marketing/images/blog/2026/12/11/2026-in-review/runnersbench-macos-x.jpg)

*RunnersBench macOS leaderboard, as [shared on X on December 5, 2026](https://x.com/tuistdev/status/2129247926798979197).*

RunnersBench runs workloads like a Redis build, so it doesn't tell you how much work an Xcode build can skip. On our Mac runners, the [Xcode compilation cache](/en/docs/guides/features/cache/xcode-cache) can reuse compilation outputs from cache nodes in the same rack. That proximity is something we can design for because we control where the machines sit and how they're connected. The cache also works from developer laptops and other CI providers. Our [Kura cache nodes](/blog/2026/09/14/kura) in other regions bring artifacts closer to teams running builds there, so they don't have to send every request to Berlin.

The economics made sense for us, too. We could design around the optimizations we wanted to ship instead of working around someone else's rack and network. We published the [rack design](https://github.com/tuist/tuist/blob/main/infra/rack-switch-fleet/sites/larch.json) for the same reason we keep the software open: the value is in keeping the whole thing running and ready to use.

That doesn't mean we'd tell every team to buy a rack to save money. You give up some elasticity, and when demand spikes beyond the machines you have, jobs wait. We still rent our Linux servers, though we don't expect to forever. We do think there's room for better pricing and more experimentation in hosted CI, especially for Apple teams.

We've already seen some of those teams move to Tuist from established CI providers. They get [runners](/blog/2026/11/04/runners) that sit next to their cache, build and test insights that show where the time goes, and APIs to use the same compute outside CI. That combination helped our growth pick up this year. It's also the Tuist we'd imagined for a long time: we can improve both the tools developers use and the machines those tools run on.

## Why we redesigned the Tuist brand

Earlier this year, Asmit pointed out that our website still introduced us as a mobile developer tools company. That made sense when we [redesigned it in 2025](/blog/2025/11/03/website-redesign), but the product had moved on. Asmit kept the purple and the shell, then designed and built the new site himself. The part we appreciated most was that he used the redesign to make us rethink how we explain Tuist, not just how it looks.

*Before (2025): “Make mobile your competitive advantage.”*

![The 2025 Tuist homepage, with a phone surrounded by cards for mobile development features](/marketing/images/blog/2025/11/03/website-redesign/home-page.png)

*After (2026): “Less waiting. More shipping.”*

![The 2026 Tuist homepage, with the purple shell and a pitch for build infrastructure across toolchains](/marketing/images/blog/2026/12/11/2026-in-review/homepage-2026.webp)

A new homepage only goes so far. We still see the occasional “you might not need Tuist anymore” post that means “you might not need an Xcode project generator anymore.” That's a fair conversation about where we started, but it misses what we're building now. Calling us a CI service doesn't quite fit either. **We want teams to have one place to make builds and tests faster, across the toolchains they already use.** Agents can write code faster, but that code still has to build and pass its tests. We want that feedback to keep up, and we want agents to have the data to see which parts of a build graph are worth improving.

Putting Gradle and Bazel on the homepage doesn't earn us that role. The integrations have to work well enough that a team would actually retire something it uses today. We're starting to have those conversations, and what people respond to isn't just the technology. They like that they can see how it works, that we care about the details, and that they don't have to decode an order form to find out what they're buying.

That care should show up before anyone talks to us. Developer tools can feel frozen in time, and we've all used a dashboard that feels like enterprise archaeology. Agents haven't made good design matter less. We're taking the same care into marketplaces and social posts so that wherever someone first runs into Tuist, they get a clear idea of what it does and a feel for how we build it.

## How compute changed sales and growth

The move to compute meant shorter trials and bigger deals. Trying the Xcode cache could take real engineering time. With [runners](/blog/2026/11/04/runners), a team can change a few lines of CI configuration and run the same workflow on our machines to see how it compares. We still take most sales calls ourselves. Engineers can ask us technical questions on the spot, and we hear firsthand what gets in their way.

From January through October, **we billed about six times as much as we did in the same months last year.** That's giving us room to reinvest in the team and the fleet. Total runner minutes more than doubled from September to October, then rose another 17% in November. We have to pay for new machines up front, so we're onboarding customers gradually while we add capacity.

We also closed deals in Korea 🇰🇷, where we already had a strong community, and in India, which was newer territory for us. We got to share [how Toss sped up local builds](/customers/toss), and we're investing in [continuous localization](/blog/2026/11/06/continuous-localization) so more people can learn about Tuist and use it in their own language.

## Technology: Elixir, Rust, and Struo

We loved Elixir in 2025, we still love it in 2026, and we don't see that changing next year. Earlier we talked about what Kubernetes gives us: an agent can read the configuration and then check what the cluster is actually doing. Erlang gives us something similar at the application layer. The same runtime APIs that help us inspect a process on a laptop can help us understand what's happening in production.

Agents have made it easier to choose a language for the problem in front of us, even when it's not the one we know best. We chose Rust for [Kura](/blog/2026/09/14/kura), our distributed build cache, because we wanted memory safety and enough control to put a hard budget on how much memory a node can use while serving requests. It took a few iterations to get the latency where we wanted it. Kura now lets us run a mesh of cache nodes around the world, so a team doesn't have to send every build halfway across the planet to fetch an artifact. We still have work to do to reach more Bazel teams, but we like what we've built for them.

The CLI is still written in [Swift](https://www.swift.org/). As more of it becomes an interface to the server, we could see moving parts of it to Rust and keeping Xcode project generation in Swift. That's an option, not a plan. What we did invest in this year was making Tuist usable without the dashboard. The [REST API](/api/docs) and [MCP integration](https://tuist.dev/en/docs/guides/features/agentic-coding/mcp) give people and their tools more ways to work with Tuist, including setting up a project from an agent session. We still care about making the dashboard good. We just don't want to make you open it to get something done.

We've also started working on [Struo](https://struo.run), our build automation tool. It's early: we still have work to do on coverage, correctness, and performance across the toolchains we want to support. This is where a good chunk of our time (and tokens) will go. **We want existing projects to skip work they've already done, then run the work that's left in parallel across a fleet.** We'd rather help teams do less work than ask them to pay for more machines just to repeat it.

Remote development makes that idea more interesting. When an agent asks for a build from an environment that's already close to the cache and the machines ready to run it, less time goes into moving inputs and outputs around. That's the loop we want to shorten: make a change, build it, and find out whether it works while you're still thinking about it.

## Distribution: Earning trust across build systems

**AI has made it cheaper and faster to ship code, but it hasn't solved distribution.** Getting a new toolchain working can take us a couple of days. Earning the trust of teams that already use it takes longer. Take Bazel. Those teams already have a build tool. They need to know whether they can rely on Tuist's cache for the builds they run every day. We think we stand up well on features, performance, and price, but there are two options people already know and recommend. We have to give teams a reason to try Tuist on their own builds and earn their trust once they do. How it feels to use matters, too. People love [Buildkite](https://buildkite.com/), and we don't think that's an accident.

We want people to find us when they're trying to work out why CI is slow or expensive. Should you switch to Bazel, get a faster machine, or run the machines yourself? It depends on where the time and money are going. More people will ask agents these questions, and we'd like them to get a better answer than "just use bazel". That's why we wrote about [the physics of build systems](/blog/2026/08/25/the-physics-of-build-systems). We'll keep writing when we have something useful to say, not to hit an SEO or GEO target.

We'll also play with video and build tools that are useful on their own, even if you don't use Tuist. And we'll look for partners whose tools work well alongside ours.

In 2027, we want to bring together people who are figuring out what software development looks like when writing the code is less of a bottleneck. We're still working out the details, and we'll share more when we have them. For now, expect to see more of the Tuist team in person. We want to get out and meet the people trying interesting things, and give them a place to compare notes.

## What's next for remote caching and execution

In 2026, we went from supporting Xcode to also supporting Gradle, Bazel, Rust, and Mix. At the same time, our obsession with making builds faster took us all the way down to the rack. In 2027, we'll keep working on the physical layout so it's fast, reliable, and ready for the kinds of workloads teams are starting to move off their laptops. We'll take it to more regions once we're happy with the design and know we can operate it there. Before we add more build systems, we want to spend more time on the infrastructure and on Struo. The goal is to bring remote caching and execution to the projects people already have. Code still has to build and tests still have to pass, no matter who wrote it. How quickly you get that answer depends on the build tool and where the work runs.

A friend recently told me how their employer uses Bazel. They use it in CI, but not for local development. In CI, they can keep the machine coordinating the build close to the ones running the tasks. Remote development gives us a chance to do the same thing when an agent kicks off a build before anything reaches CI. We want Bazel projects to be able to use that setup out of the box, and for Struo to bring the same idea to projects that don't use Bazel. If your project uses Cargo, you should still be able to use Cargo. You should get the right result back quickly without having to think about which machine did the work. Getting there will keep us busy for a good chunk of the year, alongside the work of getting Tuist in front of more teams.

We'll try some of this on ourselves first. We have the build tools and the machines to run them, and we're curious about how we'd work together if writing the code took less time and we could validate a change right where it was made. If we trust the environment where that happens, how much of the work we do today through pull requests and their pipelines still needs to happen there? We've already changed our own answer to that once this year. We'll see how far it goes.

## Security for CI runners and sandboxes

As more teams run sensitive workloads on our machines, we have more to protect. A CI job might have access to private source code or credentials. A sandbox can stay around long after the command that started it has finished. And we have to assume that some people will try to abuse the service. We're using agents to help us review our infrastructure for gaps, and we're fixing what we find. That can't be a one-off: every time we add a new way to run work on our machines, we have to think through what that work gets access to and what happens if we get it wrong.

On the product side, we want the safer choice to be the easier one. [OIDC for CI](/en/docs/guides/server/authentication#oidc-tokens) is a good example. On supported CI providers, **a job can get a short-lived Tuist credential** instead of relying on a token someone copied into the CI settings months ago. That's one less secret for a team to store and rotate. We want to keep finding places where we can take that kind of work off customers' hands, while giving them a way to act quickly if something does go wrong.

We're also investing in forensics for when shit hits the fan. An alert can tell you something unusual happened; it doesn't necessarily tell you which jobs were affected, when it started, or what you should do about it. Those are the questions we want to be able to answer quickly. This is where the signals we mentioned earlier come in. We'd like agents to pull together what changed around an alert and put that context in front of whoever is looking into it. We still want a person making the call. We'd just rather they spend the first ten minutes working out what to do than figuring out where to look.

## What we want Tuist to do in 2027

2026 was a fun year to build Tuist. We wouldn't have guessed we could take on this many build systems, put our own Macs in a data center, and change how we work together in the same year. Agents helped us take on work we'd once have assumed needed a much bigger company. It helped that we were willing to try working differently. We don't know what our work will look like in a year or two, but we know what we want Tuist to do: give the people and agents writing code a fast, reliable way to find out if it works.

Thank you to everyone who's helped us along the way, whether you contributed to Tuist, told us where it fell short, or trusted us to run your builds. It means a lot that you believe in what we're trying to build. If something in this post stuck with you and you'd like to talk about it, [drop us a note](mailto:contact@tuist.dev). We'd love to hear what you're working on and what you think we should be paying attention to.
