import FileSystem
import Foundation
import Mockable
import Path
import TuistProcess

@Mockable
public protocol SwiftBackDeploymentLibrariesProviding: Sendable {
    /// `LD_RUNPATH_SEARCH_PATHS` entries exposing the active toolchain's Swift back-deployment
    /// compatibility dylibs (`libswiftCompatibilitySpan` and friends). Entries use build settings
    /// (`$(TOOLCHAIN_DIR)`, `$(PLATFORM_NAME)`) so generated projects stay portable.
    func runpathSearchPaths() async throws -> [String]
}

/// Swift ships back-deployment compatibility dylibs in a versioned prebuilt directory inside the
/// toolchain (`usr/lib/swift-6.2/$(PLATFORM_NAME)`), separate from the runtime in the SDK/OS.
/// SPM products that adopt back-deployed stdlib types (Span, RawSpan, ...) reference them via
/// `@rpath`, so the directory has to be exposed to dyld through `LD_RUNPATH_SEARCH_PATHS` or
/// loading the product fails with `Library not loaded: @rpath/libswiftCompatibilitySpan.dylib`.
///
/// `swift-6.2` is a Swift ABI version marker rather than the compiler version: it stays constant
/// across compiler releases (Swift 6.2, 6.3.x, ... all ship `swift-6.2`), which is why the Xcode
/// build system hardcodes it in `swift-build` (`LinkerTools.computeRPaths` and
/// `EmbedSwiftStdLibTaskAction`). We mirror that here by always emitting `swift-6.2`, and only
/// additionally discover other `swift-*` segments the active toolchain may ship. The toolchain
/// path is emitted directly (instead of setting `ADD_TOOLCHAIN_SPAN_BACK_DEPLOY_RPATH`) so the run
/// path is present regardless of the Xcode build-system version, which matters for prebuilt SPM
/// artifacts that already carry the `@rpath/libswiftCompatibilitySpan.dylib` load command.
public final class SwiftBackDeploymentLibrariesProvider: SwiftBackDeploymentLibrariesProviding, Sendable {
    @TaskLocal public static var current: SwiftBackDeploymentLibrariesProviding = SwiftBackDeploymentLibrariesProvider()

    /// Package targets hold the runpaths in `<prefix>_build` and reference `$(<prefix>_$(ACTION))`, so archives,
    /// whose actions aren't `build`, don't embed the build machine's toolchain path.
    public static let runpathsSettingPrefix = "TUIST_SWIFT_BACK_DEPLOYMENT_RUNPATHS"

    private static let compatibilitySpanDylib = "libswiftCompatibilitySpan.dylib"
    /// The versioned segment Apple's toolchains ship the Span back-deployment dylibs under. It is a
    /// Swift ABI marker that stays constant across compiler releases (6.3.x still uses `swift-6.2`),
    /// so it is hardcoded rather than derived from the active toolchain's compiler version.
    private static let spanBackDeploymentSegment = "swift-6.2"

    /// `PackageInfoMapper` asks once per package target, all at once: without coalescing, each
    /// caller missed the cache and ran its own `xcrun --find swiftc`. With xcrun's cache cold, as
    /// after a Mac boots, each of those runs `xcodebuild -find`, and 229 of them at once (tuist/tuist)
    /// added about 25 seconds to a generate.
    private let cachedRunpathSearchPaths: AsyncCaching<[String]>

    public init(commandRunner: CommandRunning = CommandRunner(), fileSystem: FileSysteming = FileSystem()) {
        cachedRunpathSearchPaths = AsyncCaching {
            await Self.resolveRunpathSearchPaths(commandRunner: commandRunner, fileSystem: fileSystem)
        }
    }

    public func runpathSearchPaths() async throws -> [String] {
        await cachedRunpathSearchPaths.value()
    }

    private static func resolveRunpathSearchPaths(commandRunner: CommandRunning, fileSystem: FileSysteming) async -> [String] {
        // Always include the canonical Span back-deployment segment so a failed or empty toolchain
        // scan (e.g. `xcrun` unavailable, unexpected layout) doesn't silently drop the run path.
        // This matches `swift-build`, which hardcodes `swift-6.2` instead of scanning.
        var segments: Set<String> = [Self.spanBackDeploymentSegment]
        if let libraryDirectory = try? await toolchainLibraryDirectory(commandRunner: commandRunner) {
            segments.formUnion(await discoveredCompatibilitySpanSegments(in: libraryDirectory, fileSystem: fileSystem))
        }
        return segments.sorted()
            .map { "$(TOOLCHAIN_DIR)/usr/lib/\($0)/$(PLATFORM_NAME)" }
    }

    private static func toolchainLibraryDirectory(commandRunner: CommandRunning) async throws -> AbsolutePath {
        let swiftcPath = try AbsolutePath(validating: try await commandRunner
            .capture(arguments: ["/usr/bin/xcrun", "--find", "swiftc"])
            .trimmingCharacters(in: .whitespacesAndNewlines))
        // <toolchain>/usr/bin/swiftc -> <toolchain>/usr/lib
        return swiftcPath.parentDirectory.parentDirectory.appending(component: "lib")
    }

    private static func discoveredCompatibilitySpanSegments(
        in libraryDirectory: AbsolutePath,
        fileSystem: FileSysteming
    ) async -> Set<String> {
        let entries = (try? await fileSystem.contentsOfDirectory(libraryDirectory)) ?? []
        var segments = Set<String>()
        for entry in entries where entry.basename.hasPrefix("swift-") {
            if await shipsCompatibilitySpan(in: entry, fileSystem: fileSystem) {
                segments.insert(entry.basename)
            }
        }
        return segments
    }

    private static func shipsCompatibilitySpan(in segmentDirectory: AbsolutePath, fileSystem: FileSysteming) async -> Bool {
        let platforms = (try? await fileSystem.contentsOfDirectory(segmentDirectory)) ?? []
        for platform in platforms {
            let dylib = platform.appending(component: Self.compatibilitySpanDylib)
            if (try? await fileSystem.exists(dylib)) == true {
                return true
            }
        }
        return false
    }
}

#if DEBUG
    extension SwiftBackDeploymentLibrariesProvider {
        public static var mocked: MockSwiftBackDeploymentLibrariesProviding? {
            current as? MockSwiftBackDeploymentLibrariesProviding
        }
    }
#endif
