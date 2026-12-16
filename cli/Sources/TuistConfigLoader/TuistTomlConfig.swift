import Foundation
import TuistConfig

struct TuistTomlConfig: Equatable, Sendable, Decodable {
    struct Network: Equatable, Sendable, Decodable {
        let proxy: Bool?
        let caCertificate: String?

        init(proxy: Bool? = nil, caCertificate: String? = nil) {
            self.proxy = proxy
            self.caCertificate = caCertificate
        }

        private enum CodingKeys: String, CodingKey {
            case proxy
            case caCertificate = "ca_certificate"
        }
    }

    /// `[test_insights.coverage]`, read by projects whose only configuration is this file (Cargo): `upload`, and
    /// `paths`, the globs relative to the workspace root coverage and coverage-based selection act on (`!` excludes).
    struct TestInsights: Equatable, Sendable, Decodable {
        struct Coverage: Equatable, Sendable, Decodable {
            let upload: Bool?
            let paths: [String]?
            /// `scope = "test"` also records what each test executed, `"run"` the run's coverage alone; unset, `"test"` with
            /// the coverage selective testing strategy and `"run"` otherwise.
            let scope: String?

            init(upload: Bool? = nil, paths: [String]? = nil, scope: String? = nil) {
                self.upload = upload
                self.paths = paths
                self.scope = scope
            }
        }

        let coverage: Coverage?
    }

    /// `[selective_testing]`: `strategy = "coverage"` opts into coverage-based test selection, `tracked_files` lists
    /// globs relative to the workspace root a change to which runs every test, and `local = true` selects outside CI too
    /// (Cargo).
    struct SelectiveTesting: Equatable, Sendable, Decodable {
        let strategy: String?
        let trackedFiles: [String]?
        var local: Bool?

        private enum CodingKeys: String, CodingKey {
            case strategy
            case trackedFiles = "tracked_files"
            case local
        }
    }

    let project: String?
    let url: URL?
    let network: Network?
    let testInsights: TestInsights?
    let selectiveTesting: SelectiveTesting?

    init(
        project: String? = nil,
        url: URL? = nil,
        network: Network? = nil,
        testInsights: TestInsights? = nil,
        selectiveTesting: SelectiveTesting? = nil
    ) {
        self.project = project
        self.url = url
        self.network = network
        self.testInsights = testInsights
        self.selectiveTesting = selectiveTesting
    }

    private enum CodingKeys: String, CodingKey {
        case project
        case url
        case network
        case testInsights = "test_insights"
        case selectiveTesting = "selective_testing"
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        project = try container.decodeIfPresent(String.self, forKey: .project)
        if let urlString = try container.decodeIfPresent(String.self, forKey: .url) {
            guard let parsed = URL(string: urlString) else {
                throw DecodingError.dataCorruptedError(
                    forKey: .url,
                    in: container,
                    debugDescription: "Invalid URL: \(urlString)"
                )
            }
            url = parsed
        } else {
            url = nil
        }
        network = try container.decodeIfPresent(Network.self, forKey: .network)
        testInsights = try container.decodeIfPresent(TestInsights.self, forKey: .testInsights)
        selectiveTesting = try container.decodeIfPresent(SelectiveTesting.self, forKey: .selectiveTesting)
    }
}
