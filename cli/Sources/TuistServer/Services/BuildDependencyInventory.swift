import Foundation
#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif
import TuistHTTP

/// Partial resolved evidence, not a claim that a package was compiled or linked.
public struct BuildDependencyInventory: Sendable {
    public enum Source: String, Sendable {
        case swiftpm, cargo, bzlmod

        var system: String {
            switch self {
            case .swiftpm: return "xcode"
            case .cargo: return "cargo"
            case .bzlmod: return "bazel"
            }
        }

        var scope: String {
            switch self {
            case .swiftpm: return "swiftpm-pins"
            case .cargo: return "cargo-packages"
            case .bzlmod: return "bzlmod-modules"
            }
        }
    }

    private let source: Source
    private var seen = Set<[String: String]>()
    private var prefix: Data

    public init(_ source: Source) {
        self.source = source
        prefix = Data(#"{"version":1,"scope":"\#(source.scope)","dependencies":["#.utf8)
    }

    private static func identifier(_ value: String) -> Bool {
        (1 ... 512).contains(value.utf8.count) && value != "." && value != ".." && value.utf8.allSatisfy {
            switch $0 {
            case 48 ... 57, 65 ... 90, 97 ... 122, 43, 45, 46, 95: return true
            default: return false
            }
        }
    }

    public mutating func add(name: String, version: String, revision: String? = nil, publicRegistry: Bool = false) {
        add(
            name: name,
            version: version,
            revision: revision,
            namespace: source.rawValue + (publicRegistry ? ".public" : ".other")
        )
    }

    mutating func add(name: String, version: String, revision: String?, namespace: String) {
        guard seen.count < 5000, Self.identifier(name), version.isEmpty || Self.identifier(version),
              revision.map(Self.identifier) ?? true, !version.isEmpty || revision != nil else { return }
        var row = ["namespace": namespace, "name": name, "version": version]
        row["revision"] = revision
        guard !seen.contains(row), let data = try? JSONEncoder().encode(row),
              prefix.count + data.count + (seen.isEmpty ? 2 : 3) <= 1024 * 1024 else { return }
        if !seen.isEmpty { prefix.append(contentsOf: ",".utf8) }
        prefix.append(data)
        seen.insert(row)
    }

    var body: Data? { seen.isEmpty ? nil : prefix + Data("]}".utf8) }

    public static func readLockfile(_ url: URL) -> Data? {
        let limit = 8 * 1024 * 1024
        guard let attributes = try? FileManager.default.attributesOfItem(atPath: url.path),
              attributes[.type] as? FileAttributeType == .typeRegular,
              let file = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? file.close() }
        guard let data = try? file.read(upToCount: limit + 1), data.count <= limit else { return nil }
        return data
    }

    public func upload(
        fullHandle: String, serverURL: URL, buildID: String,
        authentication: ServerAuthenticationControlling = ServerAuthenticationController()
    ) async {
        guard !seen.isEmpty, let token = try? await authentication.authenticationToken(serverURL: serverURL) else { return }
        await upload(fullHandle: fullHandle, serverURL: serverURL, buildID: buildID, token: token.value) { request in
            let (data, response) = try await BuildMetadata.nonRedirectingSession.data(for: request)
            return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
        }
    }

    func upload(
        fullHandle: String, serverURL: URL, buildID: String, token: String,
        send: (URLRequest) async throws -> (Int, Data)
    ) async {
        struct Capabilities: Decodable { let version: Int }
        // swiftlint:disable:next identifier_name
        struct Invocation: Decodable { let invocation_id: String }
        guard let body, !token.isEmpty, !token.contains(where: \.isWhitespace),
              let handles = try? FullHandleService().parse(fullHandle),
              [handles.accountHandle, handles.projectHandle, buildID].allSatisfy(Self.identifier),
              ["http", "https"].contains(serverURL.scheme ?? ""), serverURL.host != nil,
              serverURL.user == nil, serverURL.password == nil, serverURL.query == nil, serverURL.fragment == nil else { return }
        let project = serverURL.appendingPathComponent("api/projects/\(fullHandle)")
        func request(_ path: String) -> URLRequest {
            var request = URLRequest(url: project.appendingPathComponent(path))
            request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Accept")
            return request
        }
        // Bazel sends BES itself, asynchronously. Do not guess whether it reached this project.
        if source == .bzlmod {
            guard let (status, data) = try? await send(request("bazel/invocations/\(buildID)")), status == 200,
                  (try? JSONDecoder().decode(Invocation.self, from: data))?.invocation_id == buildID else { return }
        }
        guard let (status, data) = try? await send(request("dependencies/capabilities")), status == 200,
              (try? JSONDecoder().decode(Capabilities.self, from: data))?.version == 1 else { return }
        var put = request("dependencies/\(source.system)/\(buildID)")
        put.httpMethod = "PUT"
        put.setValue("application/json", forHTTPHeaderField: "Content-Type")
        put.httpBody = body
        _ = try? await send(put)
    }
}
