#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif
import Foundation
import Synchronization

/// Takes the checkout's machine-specific roots out of cache keys and stored text, as Bazel's `rules_rust` and blaze do,
/// so another checkout path or machine finds the same entries. Compiled outputs are made path-free separately, by
/// `--remap-path-prefix`; dep-info files and rustc's artifact notifications must name real paths, so they are stored
/// with placeholders and given this machine's roots back when restored.
struct CargoRelocation: Equatable {
    struct Root: Equatable {
        let path: String
        let placeholder: String
        let remapped: String
    }

    /// A root whose path contains another's comes first, so a target directory inside the workspace, or a `/private`
    /// spelling, is matched before the path inside it. Not by length: the order of `remapArguments` is part of keys,
    /// and a target directory shorter than the sysroot in one checkout can be longer in another.
    let roots: [Root]

    init(environment: [String: String], sysroot: URL) {
        let home = environment["CARGO_HOME"] ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".cargo").path
        var roots = [
            Root(path: sysroot.path, placeholder: "@@TUIST_SYSROOT@@", remapped: "/tuist/sysroot"),
            Root(
                path: URL(fileURLWithPath: home).standardizedFileURL.path,
                placeholder: "@@TUIST_CARGO_HOME@@",
                remapped: "/tuist/cargo"
            ),
        ]
        if let target = environment["TUIST_CARGO_TARGET_DIR"] {
            roots.append(Root(
                path: URL(fileURLWithPath: target).standardizedFileURL.path, placeholder: "@@TUIST_TARGET@@",
                remapped: "/tuist/target"
            ))
        }
        if let workspace = environment["TUIST_CARGO_WORKSPACE_ROOT"] {
            roots.append(Root(
                path: URL(fileURLWithPath: workspace).standardizedFileURL.path, placeholder: "@@TUIST_WORKSPACE@@", remapped: "."
            ))
        }
        roots = roots.filter { $0.path.count > 1 && ($0.path as NSString).isAbsolutePath }
        // macOS's `/var`, `/tmp` and `/etc` are links into `/private`; tools name a checkout under `$TMPDIR` either way.
        // Linux has no `/private`: placeholders would give back paths that do not exist, which read as absent inputs.
        #if os(macOS)
            roots += roots.filter { Self.canonical("/private" + $0.path) == $0.path }
                .map { Root(path: "/private" + $0.path, placeholder: $0.placeholder, remapped: $0.remapped) }
        #endif
        let contained = roots.map { root in roots.filter { $0.path != root.path && root.path.contains($0.path) }.count }
        self.roots = zip(roots, contained).sorted { first, second in
            if first.1 != second.1 { return first.1 > second.1 }
            if first.0.placeholder != second.0.placeholder { return first.0.placeholder < second.0.placeholder }
            return first.0.path.hasPrefix("/private/") && !second.0.path.hasPrefix("/private/")
        }.map(\.0)
    }

    /// A lexically standardized path that spells macOS's `/private` links like `standardizedFileURL` does for
    /// existing paths, but also for paths that no longer exist, such as a compiler's deleted scratch files.
    static func canonical(_ path: String) -> String {
        // A recorded run logs thousands of paths, nearly all absolute and already standard, and Foundation's
        // standardization costs microseconds each on Linux.
        let standardized = isStandard(path) ? path
            // Not a directory hint, so Foundation does not stat the path to guess one; `.path` is the same either way.
            : URL(fileURLWithPath: path, isDirectory: false).standardized.path
        for link in ["/var", "/tmp", "/etc"]
            where standardized == "/private" + link || standardized.hasPrefix("/private" + link + "/")
        {
            return String(standardized.dropFirst("/private".count))
        }
        return standardized
    }

    /// Whether `path` is absolute and has no empty, `.` or `..` component and no trailing slash: what standardizing it
    /// returns unchanged.
    private static func isStandard(_ path: String) -> Bool {
        let bytes = path.utf8
        guard bytes.first == UInt8(ascii: "/") else { return false }
        if bytes.count == 1 { return true }
        var component = 0
        var dots = 0
        for byte in bytes.dropFirst() {
            if byte == UInt8(ascii: "/") {
                if component == 0 || component == dots && dots <= 2 { return false }
                component = 0
                dots = 0
            } else {
                component += 1
                if byte == UInt8(ascii: ".") { dots += 1 }
            }
        }
        return component > 0 && !(component == dots && dots <= 2)
    }

    /// rustc applies the last matching mapping, so the broadest root comes first. The workspace maps to `.`, as
    /// Bazel's `-fdebug-prefix-map=$PWD=.` does, not to an empty path: rustc then omits the compilation directory, and
    /// ld64 leaves compile units without one out of a binary's debug map, so lldb found no workspace crate in it.
    var remapArguments: [String] {
        roots.reversed().map { "--remap-path-prefix=\($0.path)=\($0.remapped)" }
    }

    /// The same mappings for clang's debug information, which also applies the last matching one.
    var debugPrefixMapArguments: [String] {
        roots.reversed().map { "-fdebug-prefix-map=\($0.path)=\($0.remapped)" }
    }

    /// Replaces each root that appears as a whole path prefix: `/a/proj` matches `/a/proj` and `/a/proj/x`, never
    /// `/a/project`.
    func relative(_ text: String) -> String {
        #if !os(Windows)
            guard text.contains("/") else { return text }
        #endif
        var result = text
        for root in roots {
            var output = ""
            var rest = Substring(result)
            while let range = rest.range(of: root.path) {
                let next = range.upperBound == rest.endIndex ? nil : rest[range.upperBound]
                output += rest[..<range.lowerBound]
                if next == nil || next == "/" || !(next!.isLetter || next!.isNumber || "._-".contains(next!)) {
                    output += root.placeholder
                } else {
                    output += rest[range]
                }
                rest = rest[range.upperBound...]
            }
            result = output + rest
        }
        return result
    }

    /// Restores this machine's roots, or `nil` when the text names a root this machine does not have.
    func absolute(_ text: String) -> String? {
        var result = text
        for root in roots {
            result = result.replacingOccurrences(of: root.placeholder, with: root.path)
        }
        return result.contains("@@TUIST_") ? nil : result
    }

    /// Roots whose absolute paths an output names in what it does, such as a string from `env!("CARGO_MANIFEST_DIR")`:
    /// such an output only behaves the same at that path. A Mach-O image's link-edit segment is skipped, since its
    /// debug map names object files by absolute path without affecting behavior; a linked binary is stored with the
    /// `.dSYM` debuggers read instead, which `CargoRecordedInvocation.unkeyedRoots` leaves unscanned.
    func boundRoots(in data: Data) -> [Root] {
        let scanned = Self.behavioralBytes(data)
        #if os(Windows)
            return roots.filter { root in
                let path = CargoProcess.path(root.path)
                return [path, path.replacingOccurrences(of: "/", with: "\\")].contains { scanned.range(of: Data($0.utf8)) != nil }
            }
        #else
            // `memmem`: on Linux `Data.range(of:)` compares byte by byte, and a linked binary is tens of megabytes.
            return scanned.withUnsafeBytes { haystack in
                roots.filter { root in
                    Array(root.path.utf8).withUnsafeBytes { needle in
                        guard let base = haystack.baseAddress, let pattern = needle.baseAddress,
                              needle.count > 0 else { return false }
                        return memmem(base, haystack.count, pattern, needle.count) != nil
                    }
                }
            }
        #endif
    }

    /// `boundRoots(in:)` of a file, remembered under the file's identity: a compilation's publication scans its outputs
    /// and unit collection scans the same files again after Cargo exits, gigabytes of rlibs that changed in between only
    /// when their identity did.
    func boundRoots(of file: URL) throws -> [Root] {
        let clock = CargoInputHasher.fileClock()
        let identity = try CargoInputHasher.identity(file)
        let paths = roots.map(\.path)
        if identity.precise, let bound = Self.scanned.withLock({ $0[file.path] }), bound.identity == identity,
           bound.roots == paths
        {
            return roots.filter { bound.found.contains($0.path) }
        }
        // Mapped: a linked binary is tens of megabytes that only `memmem` reads.
        let found = boundRoots(in: try Data(contentsOf: file, options: .alwaysMapped))
        if CargoInputHasher.settled(identity, before: clock), (try? CargoInputHasher.identity(file)) == identity {
            Self.scanned.withLock { $0[file.path] = (identity, paths, Set(found.map(\.path))) }
        }
        return found
    }

    private static let scanned = Mutex<[String: (identity: CargoInputHasher.Identity, roots: [String], found: Set<String>)]>([:])

    static func behavioralBytes(_ data: Data) -> Data {
        guard data.count > 32, data.prefix(4) == Data([0xCF, 0xFA, 0xED, 0xFE]) else { return data }
        func integer<T: FixedWidthInteger>(_ offset: Int, _: T.Type) -> T? {
            guard offset + MemoryLayout<T>.size <= data.count else { return nil }
            return data[data.startIndex + offset ..< data.startIndex + offset + MemoryLayout<T>.size]
                .enumerated().reduce(T(0)) { $0 | T($1.element) << (8 * $1.offset) }
        }
        guard let count = integer(16, UInt32.self) else { return data }
        var scanned = Data(data)
        var linkEdit: Int?
        var offset = 32
        for _ in 0 ..< min(count, 4096) {
            guard let command = integer(offset, UInt32.self), let size = integer(offset + 4, UInt32.self), size >= 8,
                  offset + Int(size) <= data.count
            else { return data }
            // A dylib's own install name (LC_ID_DYLIB) names where it was linked. rustc loads proc macros by explicit
            // path, so the name never changes behavior.
            if command == 0xD {
                scanned.replaceSubrange(offset + 8 ..< offset + Int(size), with: Data(count: Int(size) - 8))
            }
            if command == 0x19, offset + 48 <= data.count,
               data[data.startIndex + offset + 8 ..< data.startIndex + offset + 24].prefix(while: { $0 != 0 })
               .elementsEqual("__LINKEDIT".utf8),
               let fileOffset = integer(offset + 40, UInt64.self), fileOffset <= UInt64(data.count)
            {
                linkEdit = Int(fileOffset)
            }
            offset += Int(size)
        }
        return linkEdit.map { scanned.prefix($0) } ?? scanned
    }

    func relative(_ data: Data) -> Data? {
        String(data: data, encoding: .utf8).map { Data(relative($0).utf8) }
    }

    func absolute(_ data: Data) -> Data? {
        String(data: data, encoding: .utf8).flatMap(absolute).map { Data($0.utf8) }
    }
}
