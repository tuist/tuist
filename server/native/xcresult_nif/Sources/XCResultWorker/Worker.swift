import Darwin
import Foundation

/// The program the server starts for each uploaded result bundle, so that nothing a customer
/// uploaded is opened by a process that holds the server's secrets.
///
///     xcresult-worker isolate <job directory> <seconds> decompress <archive> <destination> <max bytes> <max entries> <output>
///     xcresult-worker isolate <job directory> <seconds> parse <bundle> <root directory> <output>
///
/// `isolate` runs the command after it as `Isolation` describes. Each command writes one JSON
/// document to `<output>`, inside the job's directory: its result when it exits with 0, or a
/// failure with a `code` when it exits with 1. `Isolation.Status` lists what else `isolate` exits
/// with. What the command printed is in `xcresult-worker.log` in the job's directory.
@main
enum Worker {
    static func main() {
        // Results can be large and hold customer data, so only this account may read them.
        umask(0o077)
        let arguments = Array(CommandLine.arguments.dropFirst())
        do {
            switch (arguments.first, arguments.count) {
            case ("isolate", 4...):
                guard let seconds = Int(arguments[2]) else { usage() }
                try exit(Isolation.supervise(
                    jobDirectory: arguments[1], seconds: seconds, command: Array(arguments.dropFirst(3))
                ))
            case ("enter", 4...):
                guard let account = uid_t(arguments[1]) else { usage() }
                try Isolation.enter(account: account, jobDirectory: arguments[2], command: Array(arguments.dropFirst(3)))
            case ("parse", 4):
                let result = parseResultBundle(path: arguments[1], rootDirectory: arguments[2])
                try finish(result.output, succeeded: result.succeeded, at: arguments[3])
            case ("decompress", 6):
                guard let maxBytes = UInt64(arguments[3]), let maxEntries = UInt64(arguments[4]) else { usage() }
                let failure = decompressArchive(
                    arguments[1], into: arguments[2], maxBytes: maxBytes, maxEntries: maxEntries
                )
                try finish(failure ?? Data("{}".utf8), succeeded: failure == nil, at: arguments[5])
            default:
                usage()
            }
        } catch {
            FileHandle.standardError.write(Data("xcresult-worker: \(error)\n".utf8))
            exit(70)
        }
    }

    private static func finish(_ output: Data, succeeded: Bool, at path: String) throws -> Never {
        try output.write(to: URL(fileURLWithPath: path))
        exit(succeeded ? 0 : 1)
    }

    private static func usage() -> Never {
        FileHandle.standardError.write(Data("xcresult-worker: invalid arguments\n".utf8))
        exit(64)
    }
}
