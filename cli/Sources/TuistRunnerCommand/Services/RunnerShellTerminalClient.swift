import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

#if canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#elseif canImport(Darwin)
    import Darwin
#elseif os(Windows)
    import WinSDK
#endif

enum RunnerShellTerminalClientError: LocalizedError, Equatable {
    case notInteractive

    var errorDescription: String? {
        switch self {
        case .notInteractive:
            return "Runner shell access requires an interactive terminal."
        }
    }
}

public struct RunnerShellRemoteExitError: Error, Equatable {
    public let status: Int32

    public init(status: Int32) {
        self.status = status
    }
}

protocol RunnerShellTerminalClienting {
    func attach(to session: RunnerShellSession, authenticationToken: String) async throws
}

struct RunnerShellTerminalClient: RunnerShellTerminalClienting {
    private let urlSession: URLSession

    init(urlSession: URLSession = .tuistShared) {
        self.urlSession = urlSession
    }

    func attach(to session: RunnerShellSession, authenticationToken: String) async throws {
        let terminalMode = try TerminalRawMode()
        var request = URLRequest(url: session.websocketURL)
        request.setValue("Bearer \(authenticationToken)", forHTTPHeaderField: "Authorization")
        request.setValue(session.websocketProtocol, forHTTPHeaderField: "x-tuist-runner-shell-token")
        let webSocketTask = urlSession.webSocketTask(with: request)
        let inputForwarder = StandardInputForwarder(webSocketTask: webSocketTask)
        let resizeObserver = TerminalResizeObserver {
            Task {
                try? await Self.sendResize(to: webSocketTask)
            }
        }

        defer {
            inputForwarder.stop()
            resizeObserver.cancel()
            webSocketTask.cancel(with: .goingAway, reason: nil)
            terminalMode.restore()
        }

        webSocketTask.resume()
        inputForwarder.start()
        try await Self.sendResize(to: webSocketTask)
        try await receiveOutput(from: webSocketTask)
    }

    private func receiveOutput(from webSocketTask: URLSessionWebSocketTask) async throws {
        do {
            while true {
                switch try await webSocketTask.receive() {
                case let .data(data):
                    FileHandle.standardOutput.write(data)
                case let .string(text):
                    guard let exitStatus = Self.exitStatus(for: text) else {
                        continue
                    }

                    if exitStatus == 0 {
                        return
                    }

                    throw RunnerShellRemoteExitError(status: Int32(clamping: exitStatus))
                @unknown default:
                    continue
                }
            }
        } catch {
            if (error as? URLError)?.code == .cancelled {
                return
            }

            throw error
        }
    }

    private static func sendResize(to webSocketTask: URLSessionWebSocketTask) async throws {
        let size = TerminalSize.current()
        let payload = try JSONEncoder().encode(size)
        guard let text = String(data: payload, encoding: .utf8) else { return }

        try await webSocketTask.send(.string(text))
    }

    static func exitStatus(for text: String) -> Int? {
        guard let data = text.data(using: .utf8),
              let message = try? JSONDecoder().decode(RunnerShellControlMessage.self, from: data)
        else {
            return nil
        }

        guard message.type == "exit" else { return nil }
        return message.status
    }
}

private struct TerminalSize: Encodable, Equatable {
    let type = "resize"
    let columns: Int
    let rows: Int

    static func current() -> TerminalSize {
        #if os(Windows)
            var info = CONSOLE_SCREEN_BUFFER_INFO()
            if GetConsoleScreenBufferInfo(GetStdHandle(STD_OUTPUT_HANDLE), &info) {
                let window = info.srWindow
                return TerminalSize(columns: Int(window.Right - window.Left) + 1, rows: Int(window.Bottom - window.Top) + 1)
            }
        #else
            var size = winsize()

            #if os(Linux)
                let request = UInt(TIOCGWINSZ)
            #else
                let request = TIOCGWINSZ
            #endif

            if ioctl(STDOUT_FILENO, request, &size) == 0, size.ws_col > 0, size.ws_row > 0 {
                return TerminalSize(columns: Int(size.ws_col), rows: Int(size.ws_row))
            }
        #endif

        return TerminalSize(columns: 80, rows: 24)
    }
}

private struct RunnerShellControlMessage: Decodable {
    let type: String
    let status: Int?
}

private final class TerminalRawMode {
    #if os(Windows)
        private let input = GetStdHandle(STD_INPUT_HANDLE)
        private let output = GetStdHandle(STD_OUTPUT_HANDLE)
        private let inputCodePage = GetConsoleCP()
        private let outputCodePage = GetConsoleOutputCP()
        private var inputMode: DWORD = 0
        private var outputMode: DWORD = 0

        init() throws {
            guard GetConsoleMode(input, &inputMode), GetConsoleMode(output, &outputMode) else {
                throw RunnerShellTerminalClientError.notInteractive
            }
            let raw = inputMode & ~DWORD(ENABLE_ECHO_INPUT | ENABLE_LINE_INPUT | ENABLE_PROCESSED_INPUT)
            guard SetConsoleMode(input, raw | DWORD(ENABLE_VIRTUAL_TERMINAL_INPUT)),
                  SetConsoleMode(output, outputMode | DWORD(ENABLE_VIRTUAL_TERMINAL_PROCESSING)),
                  SetConsoleCP(UINT(CP_UTF8)), SetConsoleOutputCP(UINT(CP_UTF8))
            else {
                restore()
                throw RunnerShellTerminalClientError.notInteractive
            }
        }

        func restore() {
            SetConsoleMode(input, inputMode)
            SetConsoleMode(output, outputMode)
            SetConsoleCP(inputCodePage)
            SetConsoleOutputCP(outputCodePage)
        }
    #else
        private var original = termios()
        private var restored = false

        init() throws {
            guard isatty(STDIN_FILENO) == 1, isatty(STDOUT_FILENO) == 1 else {
                throw RunnerShellTerminalClientError.notInteractive
            }

            guard tcgetattr(STDIN_FILENO, &original) == 0 else {
                throw RunnerShellTerminalClientError.notInteractive
            }

            var raw = original
            cfmakeraw(&raw)
            guard tcsetattr(STDIN_FILENO, TCSANOW, &raw) == 0 else {
                throw RunnerShellTerminalClientError.notInteractive
            }
        }

        deinit {
            restore()
        }

        func restore() {
            guard !restored else { return }
            tcsetattr(STDIN_FILENO, TCSANOW, &original)
            restored = true
        }
    #endif
}

private struct StandardInputForwarder {
    private let webSocketTask: URLSessionWebSocketTask

    init(webSocketTask: URLSessionWebSocketTask) {
        self.webSocketTask = webSocketTask
    }

    func start() {
        #if os(Windows)
            DispatchQueue(label: "tuist.runner.stdin").async { [webSocketTask] in
                let input = GetStdHandle(STD_INPUT_HANDLE)
                var bytes = [UInt8](repeating: 0, count: 4096)
                var count: DWORD = 0
                while webSocketTask.state == .running, ReadFile(input, &bytes, 4096, &count, nil), count > 0 {
                    let data = Data(bytes.prefix(Int(count)))
                    let sent = DispatchSemaphore(value: 0)
                    Task {
                        try? await webSocketTask.send(.data(data))
                        sent.signal()
                    }
                    sent.wait()
                }
                webSocketTask.cancel(with: .goingAway, reason: nil)
            }
        #else
            FileHandle.standardInput.readabilityHandler = { [webSocketTask] handle in
                let data = handle.availableData

                if data.isEmpty {
                    webSocketTask.cancel(with: .goingAway, reason: nil)
                    return
                }

                Task {
                    try? await webSocketTask.send(.data(data))
                }
            }
        #endif
    }

    func stop() {
        #if os(Windows)
            CancelIoEx(GetStdHandle(STD_INPUT_HANDLE), nil)
        #else
            FileHandle.standardInput.readabilityHandler = nil
        #endif
    }
}

private struct TerminalResizeObserver {
    #if os(Windows)
        private let source = DispatchSource.makeTimerSource(queue: .global())

        init(onResize: @escaping @Sendable () -> Void) {
            var previous = TerminalSize.current()
            source.schedule(deadline: .now(), repeating: .milliseconds(250))
            source.setEventHandler {
                let size = TerminalSize.current()
                if size != previous {
                    previous = size
                    onResize()
                }
            }
            source.resume()
        }
    #else
        private let source: DispatchSourceSignal

        init(onResize: @escaping @Sendable () -> Void) {
            signal(SIGWINCH, SIG_IGN)

            source = DispatchSource.makeSignalSource(signal: SIGWINCH, queue: DispatchQueue.global())
            source.setEventHandler(handler: onResize)
            source.resume()
        }
    #endif

    func cancel() {
        source.cancel()
    }
}
