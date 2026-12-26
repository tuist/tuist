import ArgumentParser
import Foundation
import Noora

public struct SandboxSSHConfigCommand: ParsableCommand {
    public init() {}

    public static let configuration = CommandConfiguration(
        commandName: "ssh-config",
        abstract: "Print an SSH config rule so `ssh <sandbox name>.tuist.run` reaches that sandbox.",
        discussion: """
        SSH doesn't tell the server which hostname the client typed, so `ssh <name>@tuist.run` names the sandbox \
        in the user. This rule turns `ssh <name>.tuist.run` into that for any sandbox, including ones created \
        later. It opens a shell, runs a command or forwards a sandbox port (`ssh -L`); tuist.run doesn't carry \
        scp or sftp yet, so tools that need them don't work through it. Add it once, above any \
        `Host *` block that sets a User:

            tuist sandbox ssh-config >> ~/.ssh/config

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

    /// `%n` is the hostname as typed, `<name>.<host>`; the server strips `.<host>` from the user.
    static func rule(host: String) -> String {
        """
        # Added by `tuist sandbox ssh-config`: ssh <sandbox name>.\(host)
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
