import TuistCore

/// Selects outputs without changing the compilation identities computed from the original graph.
public enum BinaryCacheSDKSelection: Equatable {
    case all
    case simulators
    case devices
    case variant(BinaryCacheVariant)

    public func fingerprints(_ fingerprints: [String: String]) -> [String: String] {
        switch self {
        case .all:
            return fingerprints
        case .simulators:
            return fingerprints
                .filter { $0.key != BinaryCacheVariant.iosDevice.rawValue && $0.key != BinaryCacheVariant.catalyst.rawValue }
        case .devices:
            return fingerprints
                .filter { $0.key == BinaryCacheVariant.iosDevice.rawValue || $0.key == BinaryCacheVariant.macos.rawValue }
        case let .variant(variant):
            // Macros run on the Mac, so a batch building them reads its dependencies' macOS slices too.
            return fingerprints.filter { $0.key == variant.rawValue || $0.key == BinaryCacheVariant.macos.rawValue }
        }
    }

    public func includes(_ variant: BinaryCacheVariant) -> Bool {
        switch self {
        case .all: true
        case .simulators: variant == .iosSimulator || variant == .macos
        case .devices: variant == .iosDevice || variant == .macos
        case let .variant(selected): selected == variant
        }
    }
}
