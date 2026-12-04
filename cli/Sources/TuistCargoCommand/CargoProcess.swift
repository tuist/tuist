import Foundation
import Path
import TuistProcess
import TuistServer

struct CargoProcess {
    let runner: CommandRunning

    func execute(_ executable: String, arguments: [String], environment: [String: String], directory: AbsolutePath) async throws {
        try await runner.runInheritingOutput(
            arguments: ["/usr/bin/env", executable] + arguments,
            environment: environment,
            workingDirectory: directory
        )
    }

    func capture(
        _ executable: String,
        arguments: [String],
        environment: [String: String],
        directory: AbsolutePath
    ) async throws -> String {
        let output = try await captureOutput(executable, arguments: arguments, environment: environment, directory: directory)
        guard let result = String(data: output.stdout, encoding: .utf8)
        else { throw CargoReportError(message: "Cargo metadata is not UTF-8.") }
        return result
    }

    func captureOutput(
        _ executable: String, arguments: [String], environment: [String: String], directory: AbsolutePath
    ) async throws -> (stdout: Data, stderr: Data) {
        var stdout = Data()
        var stderr = Data()
        // Captures are probes, never jobs: the jobserver descriptors Cargo named belong to the hook client, not to
        // the process running the probe.
        var environment = environment
        for name in ["CARGO_MAKEFLAGS", "MAKEFLAGS", "MFLAGS"] {
            environment[name] = nil
        }
        for try await event in runner.run(
            arguments: ["/usr/bin/env", executable] + arguments,
            environment: environment,
            workingDirectory: directory
        ) {
            switch event {
            case let .standardOutput(bytes):
                guard stdout.count + bytes.count <= 64_000_000
                else { throw CargoReportError(message: "Cargo metadata exceeds 64 MB.") }
                stdout.append(contentsOf: bytes)
            case let .standardError(bytes):
                guard stderr.count + bytes.count <= 1_000_000
                else { throw CargoReportError(message: "Cargo compiler diagnostics exceed 1 MB.") }
                stderr.append(contentsOf: bytes)
            }
        }
        return (stdout, stderr)
    }

    func executable(
        invocation: CargoInvocation,
        environment: [String: String],
        directory: AbsolutePath
    ) async throws -> (path: String, toolchain: String?) {
        if let configured = environment["TUIST_CARGO_EXECUTABLE"] { return (configured, nil) }
        let options = invocation.toolchain.map { ["--toolchain", $0] } ?? []
        // The active toolchain names its directory, so one rustup start answers both questions.
        if invocation.toolchain == nil, environment["RUSTUP_TOOLCHAIN"] == nil,
           let active = try? await capture(
               "rustup", arguments: ["show", "active-toolchain"], environment: environment, directory: directory
           ).components(separatedBy: " (").first?.trimmingCharacters(in: .whitespacesAndNewlines), !active.isEmpty,
           !active.contains("/")
        {
            let home = environment["RUSTUP_HOME"] ?? FileManager.default.homeDirectoryForCurrentUser
                .appendingPathComponent(".rustup").path
            let cargo = "\(home)/toolchains/\(active)/bin/cargo"
            if FileManager.default.isExecutableFile(atPath: cargo) { return (cargo, active) }
        }
        do {
            let path = try await capture(
                "rustup",
                arguments: ["which"] + options + ["cargo"],
                environment: environment,
                directory: directory
            )
            .trimmingCharacters(in: .whitespacesAndNewlines)
            if !path.isEmpty {
                let active = environment["RUSTUP_TOOLCHAIN"] == nil ? try? await capture(
                    "rustup",
                    arguments: ["show", "active-toolchain"],
                    environment: environment,
                    directory: directory
                ) : nil
                return (path, active?.components(separatedBy: " (").first?.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        } catch { if invocation.toolchain != nil { throw error } }
        // A PATH shim may decorate back into Tuist. Only fall back to native binaries.
        let headers: Set<Data> = [
            Data([0x7F, 0x45, 0x4C, 0x46]),
            Data([0xCF, 0xFA, 0xED, 0xFE]),
            Data([0xCE, 0xFA, 0xED, 0xFE]),
            Data([0xCA, 0xFE, 0xBA, 0xBE]),
        ]
        for entry in (environment["PATH"] ?? "").split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(entry)).appendingPathComponent("cargo")
            guard FileManager.default.isExecutableFile(atPath: candidate.path),
                  let file = try? FileHandle(forReadingFrom: candidate) else { continue }
            let magic = try? file.read(upToCount: 4)
            try? file.close()
            if let magic, headers.contains(magic) { return (candidate.path, nil) }
        }
        throw CargoReportError(
            message: "Cannot resolve a real Cargo executable. Set TUIST_CARGO_EXECUTABLE to its absolute path."
        )
    }

    /// Whether this process is Tuist's executable, which runs the role a link names (`CargoCommand.links`); its entry
    /// point sets it. Another host, such as a unit test, can't be started through a link.
    nonisolated(unsafe) static var startsLinks = false

    /// Makes `link` start Tuist itself, as `CargoCommand.hookArguments` reads its name, rather than a shell script:
    /// Debian's `/bin/sh` (dash) drops environment variables whose names aren't shell identifiers, such as Cargo's
    /// `CARGO_BIN_EXE_<bin-name>`, before the script runs. Cargo takes a single program for `RUSTC_WRAPPER` and
    /// `RUSTDOC`, so the role is in the link's name. A link left by another Tuist executable is replaced.
    @discardableResult
    static func installLink(at link: URL) throws -> URL {
        let target = try ownExecutable()
        if (try? FileManager.default.destinationOfSymbolicLink(atPath: link.path)) == target { return link }
        try FileManager.default.createDirectory(at: link.deletingLastPathComponent(), withIntermediateDirectories: true)
        let staging = link.deletingLastPathComponent().appendingPathComponent(".\(link.lastPathComponent)-\(UUID().uuidString)")
        try FileManager.default.createSymbolicLink(atPath: staging.path, withDestinationPath: target)
        // A rename replaces the link, or a script an earlier version wrote, atomically for concurrent sessions.
        guard rename(staging.path, link.path) == 0 else {
            try? FileManager.default.removeItem(at: staging)
            throw CargoReportError(message: "Cannot install \(link.path): \(String(cString: strerror(errno))).")
        }
        return link
    }

    static func ownExecutable() throws -> String {
        let name = CommandLine.arguments[0]
        if name.contains("/") { return URL(fileURLWithPath: name).standardizedFileURL.resolvingSymlinksInPath().path }
        for path in (ProcessInfo.processInfo.environment["PATH"] ?? "").split(separator: ":") {
            let url = URL(fileURLWithPath: String(path)).appendingPathComponent(name)
            if FileManager.default.isExecutableFile(atPath: url.path) { return url.resolvingSymlinksInPath().path }
        }
        throw CargoReportError(message: "Cannot resolve the Tuist executable for compiler observation.")
    }

    func workspace(
        executable: String,
        arguments: [String],
        directory: AbsolutePath,
        environment: [String: String]
    ) async -> (root: URL, target: URL) {
        let fallback = URL(fileURLWithPath: directory.pathString)
        guard let object = await packageMetadata(
            executable: executable, arguments: arguments, directory: directory, environment: environment
        ), let root = object["workspace_root"] as? String, let target = object["target_directory"] as? String else {
            return (fallback, fallback.appendingPathComponent("target"))
        }
        return (URL(fileURLWithPath: root), URL(fileURLWithPath: target))
    }

    func packageMetadata(
        executable: String,
        arguments: [String],
        directory: AbsolutePath,
        environment: [String: String]
    ) async -> [String: Any]? {
        var options = ["metadata", "--no-deps", "--offline", "--locked", "--format-version", "1"]
        for (index, value) in arguments.prefix(while: { $0 != "--" }).enumerated() {
            if ["--manifest-path", "--config"].contains(value), index + 1 < arguments.count { options += [
                value,
                arguments[index + 1],
            ] } else if value.hasPrefix("--manifest-path=") || value.hasPrefix("--config=") { options.append(value) }
        }
        guard let output = try? await capture(executable, arguments: options, environment: environment, directory: directory)
        else { return nil }
        return try? JSONSerialization.jsonObject(with: Data(output.utf8)) as? [String: Any]
    }
}
