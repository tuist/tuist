import Crypto
import Foundation

extension BuildDependencyInventory {
    public static func swiftPM(workspace: URL) -> Self {
        var root = workspace
        var files: [URL] = []
        if ["xcworkspace", "xcodeproj"].contains(workspace.pathExtension) {
            let container = workspace.pathExtension == "xcodeproj"
                ? workspace.appendingPathComponent("project.xcworkspace") : workspace
            files.append(container.appendingPathComponent("xcshareddata/swiftpm/Package.resolved"))
            root = workspace.deletingLastPathComponent()
        }
        files.append(root.appendingPathComponent("Package.resolved"))
        files.append(root.appendingPathComponent("Tuist/Package.resolved"))
        var result = Self(.swiftpm)
        for file in files {
            guard let data = readLockfile(file),
                  let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { continue }
            let object = json["object"] as? [String: Any] ?? json
            for pin in object["pins"] as? [[String: Any]] ?? [] {
                guard let name = (pin["identity"] ?? pin["package"]) as? String,
                      let state = pin["state"] as? [String: Any] else { continue }
                result.add(
                    name: name, version: state["version"] as? String ?? "", revision: state["revision"] as? String,
                    namespace: swiftNamespace(pin)
                )
            }
        }
        return result
    }

    private static func swiftNamespace(_ pin: [String: Any]) -> String {
        if pin["kind"] as? String == "registry" { return "swiftpm" }
        guard let location = (pin["location"] ?? pin["repositoryURL"]) as? String else { return "swiftpm" }
        var path = location.lowercased()
        if path.hasPrefix("git@github.com:") { path = "https://github.com/" + path.dropFirst(15) }
        if path.hasSuffix(".git") { path.removeLast(4) }
        guard path.range(of: #"\Ahttps://github\.com/[a-z0-9-]+/[a-z0-9_.-]+\z"#, options: .regularExpression) != nil
        else { return "swiftpm.other" }
        // Use the same source fingerprint as Struo, without transmitting the repository location.
        let digest = SHA256.hash(data: Data("swift.source.v1\nremoteSourceControl:\(path)".utf8))
        return "swiftpm.github:" + digest.map { String(format: "%02x", $0) }.joined()
    }

    public static func bzlmod(lockfile: URL) -> Self {
        var result = Self(.bzlmod)
        guard let data = readLockfile(lockfile),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return result }
        if let graph = json["moduleDepGraph"] as? [String: Any] {
            for key in graph.keys.sorted() where key != "<root>" {
                guard let module = graph[key] as? [String: Any], let name = module["name"] as? String,
                      let version = module["version"] as? String else { continue }
                result.add(
                    name: name,
                    version: version,
                    publicRegistry: module["registry"] as? String == "https://bcr.bazel.build"
                )
            }
        } else if let hashes = json["registryFileHashes"] as? [String: String] {
            // MODULE.bazel entries include unselected candidates. Only selected sources have source.json.
            for key in hashes.keys.sorted() where key.hasSuffix("/source.json") && hashes[key] != "not found" {
                let parts = key.components(separatedBy: "/")
                guard parts.count >= 4, parts[parts.count - 4] == "modules" else { continue }
                result.add(
                    name: parts[parts.count - 3], version: parts[parts.count - 2],
                    publicRegistry: parts.count == 7 && key.hasPrefix("https://bcr.bazel.build/modules/")
                )
            }
        }
        return result
    }
}
