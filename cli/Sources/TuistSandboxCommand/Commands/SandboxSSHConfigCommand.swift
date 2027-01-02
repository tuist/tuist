import ArgumentParser
import Foundation
import Noora

public struct SandboxSSHConfigCommand: ParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "ssh-config",
        abstract: "Print SSH config for `ssh <org>+<sandbox>.tuist.run`.",
        discussion: """
        Use `ssh my-org+my-app.tuist.run` to open a shell, run a command or forward a port (`ssh -L`). \
        Without the rule, use `ssh my-org+my-app@tuist.run`. Only users with a personal account can omit \
        the organization handle. The gateway doesn't support scp or sftp. Replace any earlier Tuist rule and put \
        the output above any `Host *` block that sets a User:

            tuist sandbox ssh-config

        The rule needs OpenSSH 10.0 or later, the first to expand tokens in `User`.
        """
    )

    @Option(name: .long, help: "The host that serves `ssh tuist.run`, for a server other than tuist.dev.")
    var host = "tuist.run"

    public func run() throws {
        if let major = Self.openSSHMajorVersion(Self.localSSHVersion()), major < 10 {
            throw SandboxCommandError.openSSHTooOld(major, host: host)
        }
        Noora.current.passthrough("\(Self.rule(host: host))")
    }

    /// Mark qualified hostnames so the gateway can distinguish them from literal names ending in `.<host>`.
    static func rule(host: String) -> String {
        """
        # Added by `tuist sandbox ssh-config`: ssh <org>+<sandbox>.\(host)
        Host *+*.\(host)
          HostName \(host)
          User +%n

        Host *.\(host)
          HostName \(host)
          User %n

        """
    }

    /// The major version in `ssh -V` output such as `OpenSSH_9.9p2, LibreSSL 3.3.6`.
    static func openSSHMajorVersion(_ output: String?) -> Int? {
        guard let output, let range = output.range(of: #"OpenSSH_(?:for_Windows_)?\d+"#, options: .regularExpression),
              let version = output[range].split(separator: "_").last else { return nil }
        return Int(version)
    }

    private static func localSSHVersion() -> String? {
        let process = Process()
        #if os(Windows)
            let path = ProcessInfo.processInfo.environment.first { $0.key.uppercased() == "PATH" }?.value ?? ""
            guard let executable = path.split(separator: ";").lazy.map({
                URL(fileURLWithPath: String($0)).appendingPathComponent("ssh.exe")
            }).first(where: { FileManager.default.fileExists(atPath: $0.path) }) else { return nil }
            process.executableURL = executable
            process.arguments = ["-V"]
        #else
            process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
            process.arguments = ["ssh", "-V"]
        #endif
        let pipe = Pipe()
        process.standardOutput = pipe
        process.standardError = pipe
        guard (try? process.run()) != nil else { return nil }
        process.waitUntilExit()
        return String(data: pipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8)
    }
}
