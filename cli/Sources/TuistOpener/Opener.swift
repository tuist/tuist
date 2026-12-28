import FileSystem
import Foundation
import Mockable
import Path
import TuistLogging
#if os(Windows)
    import WinSDK
#endif

enum OpeningError: FatalError, Equatable {
    case notFound(AbsolutePath)

    var type: ErrorType {
        switch self {
        case .notFound:
            return .bug
        }
    }

    var description: String {
        switch self {
        case let .notFound(path):
            return "Couldn't open file at path \(path.pathString)"
        }
    }
}

@Mockable
public protocol Opening {
    func open(path: AbsolutePath, wait: Bool) async throws
    func open(path: AbsolutePath) async throws
    func open(url: URL) throws
    func open(target: String, wait: Bool) throws
    func open(path: AbsolutePath, application: AbsolutePath) throws
    func open(path: AbsolutePath, application: AbsolutePath, wait: Bool) throws
}

public struct Opener: Opening {
    private let fileSystem: FileSysteming

    public init(
        fileSystem: FileSysteming = FileSystem()
    ) {
        self.fileSystem = fileSystem
    }

    // MARK: - Opening

    public func open(path: AbsolutePath, wait: Bool) async throws {
        if try await !fileSystem.exists(path) {
            throw OpeningError.notFound(path)
        }
        try open(target: path.pathString, wait: wait)
    }

    public func open(path: AbsolutePath) async throws {
        try await open(path: path, wait: false)
    }

    public func open(url: URL) throws {
        try open(target: url.absoluteString, wait: false)
    }

    public func open(target: String, wait: Bool) throws {
        #if os(Windows)
            try target.withCString(encodedAs: UTF16.self) { file in
                var info = SHELLEXECUTEINFOW()
                info.cbSize = DWORD(MemoryLayout.size(ofValue: info))
                info.fMask = ULONG(SEE_MASK_NOCLOSEPROCESS | SEE_MASK_NOASYNC | SEE_MASK_FLAG_NO_UI)
                info.lpFile = file
                info.nShow = Int32(SW_SHOWNORMAL)
                guard ShellExecuteExW(&info) else {
                    throw NSError(domain: "Win32", code: Int(GetLastError()))
                }
                if let process = info.hProcess {
                    defer { CloseHandle(process) }
                    if wait { WaitForSingleObject(process, INFINITE) }
                }
            }
        #elseif os(macOS) || os(Linux)
            let process = Process()
            #if os(macOS)
                process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                if wait {
                    process.arguments = ["-W", target]
                } else {
                    process.arguments = [target]
                }
            #elseif os(Linux)
                process.executableURL = URL(fileURLWithPath: "/usr/bin/xdg-open")
                process.arguments = [target]
            #endif
            try process.run()
            if wait {
                process.waitUntilExit()
            }
        #endif
    }

    public func open(path: AbsolutePath, application: AbsolutePath) throws {
        try open(path: path, application: application, wait: true)
    }

    public func open(path: AbsolutePath, application: AbsolutePath, wait: Bool) throws {
        #if os(macOS) || os(Linux) || os(Windows)
            let process = Process()
            #if os(macOS)
                process.executableURL = URL(fileURLWithPath: "/usr/bin/open")
                var arguments = [path.pathString, "-a", application.pathString]
                if wait {
                    arguments.insert("-W", at: 0)
                }
                process.arguments = arguments
            #else
                process.executableURL = URL(fileURLWithPath: application.pathString)
                process.arguments = [path.pathString]
            #endif
            try process.run()
            if wait {
                process.waitUntilExit()
            }
        #endif
    }
}
