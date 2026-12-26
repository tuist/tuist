#if canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif canImport(Darwin)
    import Darwin.C
#endif
import Foundation
import Path
import TSCBasic

/// A class to create disposable directories.
public final class TemporaryDirectory {
    /// If specified during init, the temporary directory name begins with this prefix.
    let prefix: String

    /// The full path of the temporary directory.
    public let path: Path.AbsolutePath

    /// If true, try to remove the whole directory tree before deallocating.
    let shouldRemoveTreeOnDeinit: Bool

    /// Creates a temporary directory which is automatically removed when the object of this class goes out of scope.
    ///
    /// - Parameters:
    ///     - dir: If specified the temporary directory will be created in this directory otherwise environment
    ///            variables TMPDIR, TEMP and TMP will be checked for a value (in that order). If none of the env
    ///            variables are set, dir will be set to `/tmp/`.
    ///     - prefix: The prefix to the temporary file name.
    ///     - removeTreeOnDeinit: If enabled try to delete the whole directory tree otherwise remove only if its empty.
    ///
    /// - Throws: MakeDirectoryError
    public init(
        dir: Path.AbsolutePath? = nil,
        prefix: String = "TemporaryDirectory",
        removeTreeOnDeinit: Bool = false
    ) throws {
        shouldRemoveTreeOnDeinit = removeTreeOnDeinit
        self.prefix = prefix
        #if os(Windows)
            let root = try dir ?? Path.AbsolutePath(validating: NSTemporaryDirectory())
            path = root.appending(component: prefix + "." + UUID().uuidString)
            try FileManager.default.createDirectory(atPath: path.pathString, withIntermediateDirectories: false)
        #else
            /// Construct path to the temporary directory.
            let path = try determineTempDirectory(dir.map { try .init(validating: $0.pathString) })
                .appending(try RelativePath(validating: prefix + ".XXXXXX"))

            /// Convert path to a C style string terminating with null char to be an valid input
            /// to mkdtemp method. The XXXXXX in this string will be replaced by a random string
            /// which will be the actual path to the temporary directory.
            var template = [UInt8](path.pathString.utf8).map { Int8($0) } + [Int8(0)]

            if mkdtemp(&template) == nil {
                throw MakeDirectoryError.other(errno)
            }

            self.path = try Path.AbsolutePath(validating: String(cString: template))
        #endif
    }

    /// Remove the temporary file before deallocating.
    deinit {
        if shouldRemoveTreeOnDeinit {
            _ = try? FileManager.default.removeItem(atPath: path.pathString)
        }
    }
}
