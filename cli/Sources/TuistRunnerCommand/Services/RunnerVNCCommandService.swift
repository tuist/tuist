import Foundation
import Noora
import Path
import TuistConfigLoader
import TuistEnvironment
import TuistHTTP
import TuistServer

struct RunnerVNCCommandService {
    private let configLoader: ConfigLoading
    private let serverEnvironmentService: ServerEnvironmentServicing
    private let serverAuthenticationController: ServerAuthenticationControlling
    private let sessionService: RunnerVNCSessionServicing

    init(
        configLoader: ConfigLoading = ConfigLoader(),
        serverEnvironmentService: ServerEnvironmentServicing = ServerEnvironmentService(),
        serverAuthenticationController: ServerAuthenticationControlling = ServerAuthenticationController(),
        sessionService: RunnerVNCSessionServicing = RunnerVNCSessionService()
    ) {
        self.configLoader = configLoader
        self.serverEnvironmentService = serverEnvironmentService
        self.serverAuthenticationController = serverAuthenticationController
        self.sessionService = sessionService
    }

    func run(jobRef: String, path: String?, port: Int, open: Bool) async throws {
        let directory = try await Environment.current.pathRelativeToWorkingDirectory(path)
        let config = try await configLoader.loadConfig(path: directory)
        let serverURL = try serverEnvironmentService.url(configServerURL: config.url)
        guard try await serverAuthenticationController.authenticationToken(serverURL: serverURL) != nil else {
            throw ServerSessionControllerError.unauthenticated
        }

        let sessionService = sessionService
        // Fail before listening when the job is missing, not a running macOS job, or not the caller's to attach to.
        _ = try await Noora.current.progressStep(
            message: "Requesting the runner's screen...",
            successMessage: "Runner screen requested",
            errorMessage: nil,
            showSpinner: true
        ) { _ in
            try await sessionService.create(jobRef: jobRef, serverURL: serverURL)
        }

        let password = Self.randomPassword()
        let listener = try RunnerVNCForward.listen(port: port)
        let authentication = serverAuthenticationController
        let forward = RunnerVNCForward(
            session: { try await sessionService.create(jobRef: jobRef, serverURL: serverURL) },
            token: {
                guard let token = try await authentication.authenticationToken(serverURL: serverURL, refreshIfNeeded: true)
                else { throw ServerSessionControllerError.unauthenticated }
                return token.value
            },
            password: password,
            urlSession: .tuistShared,
            onNote: { FileHandle.standardError.write(Data("tuist: \($0)\n".utf8)) }
        )

        Noora.current.passthrough(
            "Serving the runner's screen at vnc://127.0.0.1:\(listener.port) (password \(password)). Press Ctrl-C to stop.\n"
        )
        if open { Self.openViewer("vnc://:\(password)@127.0.0.1:\(listener.port)") }
        try await forward.serve(listener: listener.socket)
    }

    /// A one-time password for the local viewer. VNC Authentication only reads the first eight characters.
    private static func randomPassword() -> String {
        let alphabet = "abcdefghjkmnpqrstuvwxyzABCDEFGHJKLMNPQRSTUVWXYZ23456789"
        var password = ""
        for _ in 0 ..< 8 {
            password.append(alphabet.randomElement()!)
        }
        return password
    }

    /// Opens the address in macOS Screen Sharing, the viewer registered for `vnc://`.
    private static func openViewer(_ address: String) {
        #if os(macOS)
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
            process.arguments = [address]
            try? process.run()
        #endif
    }
}
