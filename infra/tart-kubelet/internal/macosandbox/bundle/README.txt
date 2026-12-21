The fleet image build places Darwin arm64 sbx-macos and sbx-worker here, and
their Linux arm64 builds for Linux templates in linux/, before compiling
tart-kubelet. Run go generate in internal/macosandbox for local builds.
Binaries are embedded in the kubelet artifact and unpacked by content hash.
