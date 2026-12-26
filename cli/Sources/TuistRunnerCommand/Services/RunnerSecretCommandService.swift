import Foundation
import Noora
import TuistConfigLoader
import TuistEnvironment
import TuistHTTP
import TuistNooraExtension
import TuistServer

#if canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif canImport(Darwin)
    import Darwin
#elseif os(Windows)
    import WinSDK
#endif

enum RunnerSecretCommandError: LocalizedError, Equatable {
    case emptyValue
    case consoleUnavailable

    var errorDescription: String? {
        switch self {
        case .emptyValue: "The secret's value is empty."
        case .consoleUnavailable: "Unable to read the secret securely. Pipe its value through standard input."
        }
    }
}

/// `tuist runner secret`: the account's build secrets, which jobs receive as environment variables.
struct RunnerSecretCommandService {
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let fullHandleService: FullHandleServicing
    private let remoteBuildsService: RemoteBuildsServicing

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        fullHandleService: FullHandleServicing = FullHandleService(),
        remoteBuildsService: RemoteBuildsServicing = RemoteBuildsService()
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.fullHandleService = fullHandleService
        self.remoteBuildsService = remoteBuildsService
    }

    func set(name: String, account: String?, path: String?) async throws {
        let value = try Self.readValue()
        guard !value.isEmpty else { throw RunnerSecretCommandError.emptyValue }
        let (accountHandle, serverURL) = try await resolve(account: account, path: path)
        try await remoteBuildsService.putRunnerSecret(
            accountHandle: accountHandle,
            serverURL: serverURL,
            name: name,
            value: value
        )
        Noora.current.passthrough("Set \(name) for \(accountHandle)'s runner jobs\n")
    }

    func list(account: String?, path: String?) async throws {
        let (accountHandle, serverURL) = try await resolve(account: account, path: path)
        let secrets = try await remoteBuildsService.listRunnerSecrets(accountHandle: accountHandle, serverURL: serverURL)
        guard !secrets.isEmpty else {
            Noora.current.passthrough("\(accountHandle) has no build secrets. Add one with `tuist runner secret set <NAME>`.\n")
            return
        }
        let width = secrets.map(\.name.count).max() ?? 0
        for secret in secrets {
            let padding = String(repeating: " ", count: width - secret.name.count)
            Noora.current.passthrough("\(secret.name)\(padding)  updated \(Formatters.formatDate(secret.updated_at))\n")
        }
    }

    func delete(name: String, account: String?, path: String?) async throws {
        let (accountHandle, serverURL) = try await resolve(account: account, path: path)
        try await remoteBuildsService.deleteRunnerSecret(accountHandle: accountHandle, serverURL: serverURL, name: name)
        Noora.current.passthrough("Deleted \(name)\n")
    }

    private func resolve(account: String?, path: String?) async throws -> (String, URL) {
        try await RunnerAccount.resolve(
            account: account,
            path: path,
            configLoader: configLoader,
            serverEnvironmentService: serverEnvironmentService,
            fullHandleService: fullHandleService
        )
    }

    /// Standard input when it is piped, else a prompt with echo off.
    private static func readValue() throws -> String {
        guard Environment.current.isStandardInputInteractive else {
            var value = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            if value.last == "\n" || value.last == "\r\n" { value.removeLast() }
            return value
        }
        #if os(Windows)
            let input = GetStdHandle(STD_INPUT_HANDLE)
            var original: DWORD = 0
            guard GetConsoleMode(input, &original), SetConsoleMode(input, original & ~DWORD(ENABLE_ECHO_INPUT)) else {
                throw RunnerSecretCommandError.consoleUnavailable
            }
            defer {
                SetConsoleMode(input, original)
                print("")
            }
            FileHandle.standardOutput.write(Data("Value: ".utf8))
            var value = [WCHAR]()
            var buffer = [WCHAR](repeating: 0, count: 1024)
            repeat {
                var count: DWORD = 0
                guard ReadConsoleW(input, &buffer, 1024, &count, nil), count > 0 else {
                    throw RunnerSecretCommandError.consoleUnavailable
                }
                value.append(contentsOf: buffer.prefix(Int(count)))
            } while value.last != 10
            return String(decoding: value.dropLast(value.dropLast().last == 13 ? 2 : 1), as: UTF16.self)
        #else
            var original = termios()
            let hidden = tcgetattr(STDIN_FILENO, &original) == 0
            if hidden {
                var silent = original
                silent.c_lflag &= ~tcflag_t(ECHO)
                tcsetattr(STDIN_FILENO, TCSANOW, &silent)
            }
            defer {
                if hidden {
                    tcsetattr(STDIN_FILENO, TCSANOW, &original)
                    print("")
                }
            }
            print("Value: ", terminator: "")
            fflush(stdout)
            return readLine(strippingNewline: true) ?? ""
        #endif
    }
}
