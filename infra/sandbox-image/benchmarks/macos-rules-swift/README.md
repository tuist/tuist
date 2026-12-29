# macOS rules_swift benchmark

A Bazel workspace built with `rules_swift` and `apple_support`, every action on
Tuist's macOS remote execution (`../../remote-execution-macos.md`) and the
client on Linux. `generate.sh [count]` writes `count` `swift_library` modules
(24 by default), each importing the one before it and an `objc_library`, and
`bazel build //...` compiles them and links a `swift_binary`.
`.github/workflows/remote-execution-benchmark.yml` runs it as the
`macos-rules-swift` workload.
