import FileSystem
import Foundation
import Mockable
import Path
import TuistConfig
import TuistConstants
import TuistEnvironment
import TuistHTTP

@Mockable
public protocol ConfigLoading: Sendable {
    func loadConfig(path: AbsolutePath) async throws -> TuistConfig.Tuist
    func loadCargoConfig(path: AbsolutePath) async throws -> TuistConfig.Tuist
}

public struct ConfigLoader: ConfigLoading {
    #if os(macOS)
        private let swiftConfigLoader: SwiftConfigLoading
    #endif
    private let tomlConfigLoader: TuistTomlConfigLoading

    public init() {
        #if os(macOS)
            swiftConfigLoader = SwiftConfigLoader()
        #endif
        tomlConfigLoader = TuistTomlConfigLoader()
    }

    #if os(macOS)
        init(
            swiftConfigLoader: SwiftConfigLoading,
            tomlConfigLoader: TuistTomlConfigLoading = TuistTomlConfigLoader()
        ) {
            self.swiftConfigLoader = swiftConfigLoader
            self.tomlConfigLoader = tomlConfigLoader
        }
    #else
        init(
            tomlConfigLoader: TuistTomlConfigLoading
        ) {
            self.tomlConfigLoader = tomlConfigLoader
        }
    #endif

    public func loadConfig(path: AbsolutePath) async throws -> TuistConfig.Tuist {
        #if os(macOS)
            if let _ = try await swiftConfigLoader.locateConfig(at: path) {
                let config = try await swiftConfigLoader.loadConfig(path: path)
                applyRuntimeSettings(from: config)
                return config
            }
        #endif

        if let tomlConfig = try await tomlConfigLoader.loadConfig(at: path) {
            let config = configFromToml(tomlConfig)
            applyRuntimeSettings(from: config)
            return config
        }

        applyRuntimeSettings(from: .default)
        return .default
    }

    public func loadCargoConfig(path: AbsolutePath) async throws -> TuistConfig.Tuist {
        var toml = try await tomlConfigLoader.loadConfig(at: path)
        if toml == nil { toml = try await tomlConfigLoader.loadCargoManifestConfig(at: path) }
        let config = toml.map(configFromToml) ?? .default
        applyRuntimeSettings(from: config)
        return config
    }

    private func configFromToml(_ tomlConfig: TuistTomlConfig) -> TuistConfig.Tuist {
        return TuistConfig.Tuist(
            project: .defaultGeneratedProject(),
            fullHandle: tomlConfig.project,
            inspectOptions: .init(redundantDependencies: .init(ignoreTagsMatching: [])),
            testInsights: .init(
                // Coverage paths and tracked files stay relative to the workspace root, which the Cargo client resolves
                // them from.
                coverage: .init(
                    upload: tomlConfig.testInsights?.coverage?.upload ?? false,
                    paths: tomlConfig.testInsights?.coverage?.paths ?? [],
                    scope: {
                        switch tomlConfig.testInsights?.coverage?.scope {
                        case "test": return .test
                        case "run": return .run
                        // Unset: scoped to tests for a project with the coverage strategy.
                        default: return tomlConfig.selectiveTesting?.strategy == "coverage" ? .test : .run
                        }
                    }(),
                    scopeIsExplicit: ["test", "run"].contains(tomlConfig.testInsights?.coverage?.scope)
                ),
                // Tracked files stay relative to the workspace root, which the Cargo client resolves them from.
                selectiveTesting: tomlConfig.selectiveTesting.map {
                    .init(
                        strategy: $0.strategy == "coverage" ? .coverage : nil,
                        trackedFiles: $0.trackedFiles ?? [],
                        local: $0.local ?? false
                    )
                }
            ),
            url: tomlConfig.url ?? Constants.URLs.production,
            network: .init(
                proxy: tomlConfig.network?.proxy ?? true,
                caCertificate: tomlConfig.network?.caCertificate
            )
        )
    }

    private func applyRuntimeSettings(from config: TuistConfig.Tuist) {
        HTTPSettings.current = .init(
            useEnvironmentProxy: config.network.proxy,
            caCertificatePath: config.network.caCertificate
        )
    }
}
