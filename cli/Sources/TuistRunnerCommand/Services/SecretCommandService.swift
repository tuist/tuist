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

enum SecretCommandError: LocalizedError, Equatable {
    case emptyValue
    case consoleUnavailable

    var errorDescription: String? {
        switch self {
        case .emptyValue: "The secret's value is empty."
        case .consoleUnavailable: "Unable to read the secret securely. Pipe its value through standard input."
        }
    }
}

/// `tuist secret`: the account's vaults, their secrets and what receives them.
struct SecretCommandService {
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let fullHandleService: FullHandleServicing
    private let secretsService: SecretsServicing
    private let readValue: @Sendable () throws -> String

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        fullHandleService: FullHandleServicing = FullHandleService(),
        secretsService: SecretsServicing = SecretsService(),
        readValue: @escaping @Sendable () throws -> String = { try SecretCommandService.readValue() }
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.fullHandleService = fullHandleService
        self.secretsService = secretsService
        self.readValue = readValue
    }

    func set(name: String, vault: String, account: String?, path: String?) async throws {
        let value = try readValue()
        if value.isEmpty { throw SecretCommandError.emptyValue }
        let (accountHandle, serverURL) = try await resolve(account: account, path: path)
        try await secretsService.putSecret(
            accountHandle: accountHandle,
            serverURL: serverURL,
            vault: vault,
            name: name,
            value: value
        )
        Noora.current.passthrough("Set \(name) in \(vault)\n")
    }

    func delete(name: String, vault: String, account: String?, path: String?) async throws {
        let (accountHandle, serverURL) = try await resolve(account: account, path: path)
        try await secretsService.deleteSecret(accountHandle: accountHandle, serverURL: serverURL, vault: vault, name: name)
        Noora.current.passthrough("Deleted \(name) from \(vault)\n")
    }

    func createVault(name: String, account: String?, path: String?) async throws {
        let (accountHandle, serverURL) = try await resolve(account: account, path: path)
        try await secretsService.createVault(accountHandle: accountHandle, serverURL: serverURL, name: name)
        Noora.current.passthrough(
            "Created \(name). Connect it with `tuist secret vault connect \(name) --project <PROJECT>`, or `--repository <OWNER/NAME>` for workflows.\n"
        )
    }

    func deleteVault(name: String, account: String?, path: String?) async throws {
        let (accountHandle, serverURL) = try await resolve(account: account, path: path)
        try await secretsService.deleteVault(accountHandle: accountHandle, serverURL: serverURL, name: name)
        Noora.current.passthrough("Deleted \(name)\n")
    }

    func connectVault(name: String, connection: ServerVaultConnection, account: String?, path: String?) async throws {
        let (accountHandle, serverURL) = try await resolve(account: account, path: path)
        try await secretsService.connectVault(
            accountHandle: accountHandle,
            serverURL: serverURL,
            name: name,
            connection: connection
        )
        Noora.current.passthrough("Connected \(name) to \(receivers([connection]))\n")
    }

    func disconnectVault(name: String, connection: ServerVaultConnection, account: String?, path: String?) async throws {
        let (accountHandle, serverURL) = try await resolve(account: account, path: path)
        let remaining = try await secretsService.disconnectVault(
            accountHandle: accountHandle,
            serverURL: serverURL,
            name: name,
            connection: connection
        )
        Noora.current.passthrough("Disconnected \(name) from \(receivers([connection]))\n")
        if !remaining.isEmpty {
            Noora.current.passthrough("Its secrets still reach \(receivers(remaining))\n")
        }
    }

    func events(
        vault: String?,
        secret: String?,
        type: ServerVaultEventType?,
        pageSize: Int,
        after: Int?,
        account: String?,
        path: String?,
        json: Bool
    ) async throws {
        let (accountHandle, serverURL) = try await resolve(account: account, path: path)
        let response = try await secretsService.listVaultEvents(
            accountHandle: accountHandle,
            serverURL: serverURL,
            vault: vault,
            secret: secret,
            type: type,
            pageSize: pageSize,
            after: after
        )
        if json {
            try Noora.current.json(response)
            return
        }
        guard !response.events.isEmpty else {
            Noora.current.passthrough("No events found.\n")
            return
        }
        // Lines, because a table cuts names short in a narrow terminal.
        for event in response.events {
            let details: [String?] = [
                Formatters.formatDate(event.inserted_at),
                event._type,
                "vault \(event.vault_name)",
                event.secret_name.map { "secret \($0)" },
                event.project.map(label) ?? event.repository,
                (event.user ?? event.token_name).map { "by \($0)" },
                event.workflow_job_id.map { "job \($0)" },
            ]
            Noora.current.passthrough("\(details.compactMap { $0 }.joined(separator: "  "))\n")
        }
        if let cursor = response.next_cursor {
            Noora.current.passthrough("Pass --after \(cursor) for the next page.\n")
        }
    }

    func list(account: String?, path: String?, json: Bool) async throws {
        let (accountHandle, serverURL) = try await resolve(account: account, path: path)
        let vaults = try await secretsService.listVaults(accountHandle: accountHandle, serverURL: serverURL)
        if json {
            try Noora.current.json(vaults)
            return
        }
        guard !vaults.isEmpty else {
            Noora.current.passthrough(
                "\(accountHandle) has no vaults. Create one with `tuist secret vault create <NAME>`.\n"
            )
            return
        }
        for vault in vaults {
            let connections = (vault.connections.remote_builds ?? []).map { ServerVaultConnection.remoteBuilds(project: $0) } +
                (vault.connections.workflows ?? []).map { .workflows(repository: $0) }
            Noora.current.passthrough("\(vault.name)  \(connections.isEmpty ? "not connected" : receivers(connections))\n")
            let width = vault.secrets.map(\.name.count).max() ?? 0
            for secret in vault.secrets {
                let padding = String(repeating: " ", count: width - secret.name.count)
                Noora.current.passthrough(
                    "  \(secret.name)\(padding)  updated \(Formatters.formatDate(secret.updated_at))\n"
                )
            }
        }
    }

    private func receivers(_ connections: [ServerVaultConnection]) -> String {
        var projects: [String] = []
        var repositories: [String] = []
        for connection in connections {
            switch connection {
            case let .remoteBuilds(project): projects.append(label(project))
            case let .workflows(repository): repositories.append(repository)
            }
        }
        return [("remote builds", projects), ("workflows", repositories)]
            .filter { !$0.1.isEmpty }
            .map { "\($0.0) of \($0.1.joined(separator: ", "))" }
            .joined(separator: " and ")
    }

    private func label(_ project: String) -> String {
        project == "*" ? "all projects" : project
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
    static func readValue() throws -> String {
        guard Environment.current.isStandardInputInteractive else {
            var value = String(decoding: FileHandle.standardInput.readDataToEndOfFile(), as: UTF8.self)
            if value.last == "\n" || value.last == "\r\n" { value.removeLast() }
            return value
        }
        #if os(Windows)
            let input = GetStdHandle(STD_INPUT_HANDLE)
            var original: DWORD = 0
            guard GetConsoleMode(input, &original), SetConsoleMode(input, original & ~DWORD(ENABLE_ECHO_INPUT)) else {
                throw SecretCommandError.consoleUnavailable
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
                    throw SecretCommandError.consoleUnavailable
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
