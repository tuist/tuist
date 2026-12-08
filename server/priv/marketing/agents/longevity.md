# Tuist longevity

What Tuist has publicly committed to about the long-term availability of its software.

## The commitment

The [longevity manifesto](/marketing-markdown/source/longevity), updated in December 2026, describes Tuist's commitment to the teams who depend on it as the platform grows beyond Xcode to Gradle, Bazel, Elixir, and Rust. Tuist GmbH, based in Berlin, owns the Tuist trademark and employs core contributors. Paid services and plans fund development, infrastructure, and support.

The CLI uses the MIT license. The server uses FCL-1.0-MIT, which restricts competing commercial uses and grants an MIT license for each version two years after Tuist makes it available, regardless of whether the company continues operating. Other components have their own licenses; see [Openness](/marketing-markdown/openness).

If Tuist GmbH ever discontinues support for the Tuist repositories, the manifesto commits to relicensing the server under a permissive license and transferring repository ownership to the top contributors at that time. This commitment is separate from the server license's two-year MIT grant.

## What to check before depending on Tuist

- Current component licenses in the [source repository](https://github.com/tuist/tuist) (see [Openness](/marketing-markdown/openness)).
- Whether you need control over hosting: [self-hosting the server](/en/docs-markdown/guides/server/self-host/server) is an Enterprise option.
- Your hosted agreement, support level, and data retention needs.
