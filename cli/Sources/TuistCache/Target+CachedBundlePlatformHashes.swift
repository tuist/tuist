import TuistSupport
import XcodeGraph

extension Target {
    /// The hashes a resource bundle that builds for more than one platform is cached under, one per platform.
    ///
    /// A bundle's compiled resources only work on the platform they were built for: an asset catalog compiled for
    /// tvOS has no iPhone renditions. So the warm stores each platform's build of such a bundle under its own hash,
    /// and a consumer replaces the bundle only when every platform's build is cached. Bundles that build for one
    /// platform keep the target hash. Returns nil for those and for every other product.
    public func cachedBundlePlatformHashes(targetHash: String) -> [Platform: String]? {
        guard product == .bundle, supportedPlatforms.count > 1 else { return nil }
        return Dictionary(uniqueKeysWithValues: supportedPlatforms.map { ($0, "\(targetHash)-\($0.caseValue)".md5) })
    }
}

extension Platform {
    /// The platforms a dependent embeds this platform's build of a cached bundle for. Mac Catalyst uses the iOS build,
    /// as the warm builds no Catalyst bundle.
    public var cachedBundlePlatformFilters: PlatformFilters {
        switch self {
        case .iOS: [.ios, .catalyst]
        case .macOS: [.macos]
        case .tvOS: [.tvos]
        case .watchOS: [.watchos]
        case .visionOS: [.visionos]
        }
    }
}
