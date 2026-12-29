# macOS rules_swift wide benchmark

The shape of an app split into many modules, built with `rules_swift` and
`apple_support` on Tuist's macOS remote execution
(`../../remote-execution-macos.md`) from a Linux client. `generate.sh [layers]
[width]` writes `layers` layers of `width` `swift_library` modules (4 of 32 by
default), three files each, each importing two modules of the layer below, and
a `swift_binary` that links the top layer. Every layer is `width` compiles that
can run at once, so the build measures how wide remote execution goes, where
`../macos-rules-swift`, a single chain, measures per-action overhead.
`.github/workflows/remote-execution-benchmark.yml` runs it as the
`macos-rules-swift-wide` workload.
