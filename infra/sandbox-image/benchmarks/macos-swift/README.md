# macOS remote execution benchmark

A Bazel workspace whose actions all run on Tuist's macOS remote execution
(`../../remote-execution-macos.md`): `generate.sh [count]` writes `count` Swift
modules and Objective-C files (24 by default), and `bazel build //...` compiles
each in its own action with `xcrun swiftc` or `xcrun clang`, then links and runs
them in one more. `.github/workflows/remote-execution-benchmark.yml` runs it as
the `macos-swift` workload.
