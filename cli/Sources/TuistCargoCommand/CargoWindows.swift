#if os(Windows)
    import Foundation
    import TuistServer
    import WinSDK

    enum CargoWindows {
        static func depInfo(_ text: String) -> String {
            text.replacingOccurrences(of: "\r\n", with: "\n")
                .replacingOccurrences(of: #"\\(?![ \n])"#, with: "/", options: .regularExpression)
        }

        static func executables(_ name: String, environment: [String: String], relativeTo base: URL? = nil) -> [URL] {
            let file = (name as NSString).pathExtension.isEmpty ? name + ".exe" : name
            if name.contains("/") || name.contains("\\") {
                return [URL(fileURLWithPath: file, relativeTo: base)]
            }
            let path = environment.first { $0.key.uppercased() == "PATH" }?.value ?? ""
            return path.split(separator: ";").map {
                URL(
                    fileURLWithPath: $0.trimmingCharacters(in: CharacterSet(charactersIn: "\"")),
                    isDirectory: true,
                    relativeTo: base
                ).appendingPathComponent(file)
            }
        }

        static func alive(_ pid: Int32) -> Bool {
            guard let process = OpenProcess(DWORD(SYNCHRONIZE), false, DWORD(bitPattern: pid)) else {
                return GetLastError() == ERROR_ACCESS_DENIED
            }
            defer { CloseHandle(process) }
            return WaitForSingleObject(process, 0) == WAIT_TIMEOUT
        }

        /// CreateProcessW receives one mutable command line. Quote every argument, doubling backslashes only
        /// before a quote (including the closing one), as the Windows C runtime requires.
        static func detach(_ command: [String]) -> Bool {
            let quoted = command.map { argument in
                var result = "\""
                var slashes = 0
                for character in argument {
                    if character == "\\" { slashes += 1; continue }
                    result += String(repeating: "\\", count: character == "\"" ? 2 * slashes + 1 : slashes)
                    result.append(character)
                    slashes = 0
                }
                return result + String(repeating: "\\", count: 2 * slashes) + "\""
            }.joined(separator: " ")
            var line = Array(quoted.utf16) + [0]
            var startup = STARTUPINFOW()
            startup.cb = DWORD(MemoryLayout<STARTUPINFOW>.size)
            var child = PROCESS_INFORMATION()
            guard command[0].withCString(encodedAs: UTF16.self, {
                CreateProcessW(
                    $0,
                    &line,
                    nil,
                    nil,
                    false,
                    DWORD(DETACHED_PROCESS | CREATE_NEW_PROCESS_GROUP),
                    nil,
                    nil,
                    &startup,
                    &child
                )
            }) else { return false }
            CloseHandle(child.hThread)
            CloseHandle(child.hProcess)
            return true
        }

        static func replace(_ source: String, _ destination: String) -> Bool {
            source.withCString(encodedAs: UTF16.self) { from in
                destination.withCString(encodedAs: UTF16.self) { to in
                    MoveFileExW(from, to, DWORD(MOVEFILE_REPLACE_EXISTING))
                }
            }
        }

        /// Cargo splits a target runner on whitespace, without interpreting quotes. Shorten only the directory:
        /// the executable's long name selects the Tuist hook.
        static func runner(_ link: URL) throws -> URL {
            let directory = link.deletingLastPathComponent().path
            guard directory.contains(where: \.isWhitespace) else { return link }
            var buffer = [WCHAR](repeating: 0, count: 32768)
            let size = directory.withCString(encodedAs: UTF16.self) { GetShortPathNameW($0, &buffer, 32768) }
            let short = String(decoding: buffer.prefix(Int(size)), as: UTF16.self)
            guard size > 0, size < buffer.count, !short.contains(where: \.isWhitespace) else {
                throw CargoReportError(
                    message: "Cargo needs a runner directory without spaces. Set TEMP to a path without spaces."
                )
            }
            return URL(fileURLWithPath: short, isDirectory: true).appendingPathComponent(link.lastPathComponent)
        }

        static func removeFile(_ path: String) {
            _ = path.withCString(encodedAs: UTF16.self) { DeleteFileW($0) }
        }

        /// Protect session files (including the cache grant and registered test environments) from inherited
        /// permissions on a shared TEMP directory. Child files and directories inherit the owner-only DACL.
        private static let privateAccess = "D:P(A;OICI;FA;;;OW)"

        /// Never change permissions on the broker directory named by a hook's inherited environment.
        static func isPrivate(_ directory: URL) -> Bool {
            let info = DWORD(DACL_SECURITY_INFORMATION)
            let descriptor = UnsafeMutableRawPointer.allocate(byteCount: 1024, alignment: 8)
            defer { descriptor.deallocate() }
            var required: DWORD = 0
            var text: LPWSTR?
            guard directory.path.withCString(encodedAs: UTF16.self, {
                GetFileSecurityW($0, info, descriptor, 1024, &required)
            }), ConvertSecurityDescriptorToStringSecurityDescriptorW(descriptor, 1, info, &text, nil),
            let text else { return false }
            defer { LocalFree(text) }
            return String(decodingCString: text, as: UTF16.self) == privateAccess
        }

        static func append(_ data: Data, to path: String) {
            let handle = path.withCString(encodedAs: UTF16.self) {
                CreateFileW(
                    $0,
                    DWORD(FILE_APPEND_DATA),
                    DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE),
                    nil,
                    DWORD(OPEN_ALWAYS),
                    0,
                    nil
                )
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else { return }
            defer { CloseHandle(handle) }
            var count: DWORD = 0
            _ = data.withUnsafeBytes { WriteFile(handle, $0.baseAddress, DWORD($0.count), &count, nil) }
        }

        /// An exclusive open with delete-on-close claims the name itself. No second opener can acquire an
        /// unlinked lock file, and the kernel removes it even when the compiler crashes.
        static func flight(_ path: String) throws -> UInt? {
            let handle = path.withCString(encodedAs: UTF16.self) {
                CreateFileW($0, DWORD(DELETE), 0, nil, DWORD(OPEN_ALWAYS), DWORD(FILE_FLAG_DELETE_ON_CLOSE), nil)
            }
            guard let handle, handle != INVALID_HANDLE_VALUE else {
                if GetLastError() == ERROR_SHARING_VIOLATION { return nil }
                throw CocoaError(.fileWriteUnknown)
            }
            return UInt(bitPattern: handle)
        }

        static func release(_ handle: UInt) { CloseHandle(HANDLE(bitPattern: handle)) }

        final class Lock {
            private let handle: HANDLE

            init?(_ path: String) {
                let file = path.withCString(encodedAs: UTF16.self) {
                    CreateFileW(
                        $0,
                        DWORD(GENERIC_READ) | DWORD(GENERIC_WRITE),
                        DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE),
                        nil,
                        DWORD(OPEN_ALWAYS),
                        DWORD(FILE_FLAG_OPEN_REPARSE_POINT),
                        nil
                    )
                }
                guard let file, file != INVALID_HANDLE_VALUE else { return nil }
                handle = file
            }

            deinit { CloseHandle(handle) }

            func acquire(wait: Bool = true) -> Bool {
                var offset = OVERLAPPED()
                let flags = DWORD(LOCKFILE_EXCLUSIVE_LOCK) | (wait ? 0 : DWORD(LOCKFILE_FAIL_IMMEDIATELY))
                return LockFileEx(handle, flags, 0, 1, 0, &offset)
            }

            func unlock() {
                var offset = OVERLAPPED()
                UnlockFileEx(handle, 0, 1, 0, &offset)
            }
        }
    }

    // Match the fields read from stat and timespec on Unix so the identity checks are shared.
    // swiftlint:disable identifier_name
    // File identity and change time from the same handle. FileManager's modification date alone misses
    // in-place rewrites that restore the timestamp, and the CRT stat structure has no usable inode.
    struct CargoFileStatus {
        struct Time {
            let tv_sec: Int
            let tv_nsec: Int

            init(_ ticks: Int64) {
                tv_sec = Int(ticks / 10_000_000) - 11_644_473_600
                tv_nsec = Int(ticks % 10_000_000) * 100
            }

            static func now() -> Self {
                var time = FILETIME()
                GetSystemTimeAsFileTime(&time)
                return Self(Int64(time.dwHighDateTime) << 32 | Int64(time.dwLowDateTime))
            }
        }

        let st_dev: DWORD
        let st_ino: UInt64
        let st_size: Int64
        let st_mode: DWORD
        let st_mtimespec: Time
        let st_ctimespec: Time
        let st_birthtimespec: Time
        var directory: Bool { st_mode & DWORD(FILE_ATTRIBUTE_DIRECTORY) != 0 }

        init?(_ path: String) {
            let file = path.withCString(encodedAs: UTF16.self) {
                CreateFileW(
                    $0,
                    DWORD(FILE_READ_ATTRIBUTES),
                    DWORD(FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE),
                    nil,
                    DWORD(OPEN_EXISTING),
                    DWORD(FILE_FLAG_OPEN_REPARSE_POINT | FILE_FLAG_BACKUP_SEMANTICS),
                    nil
                )
            }
            guard let file, file != INVALID_HANDLE_VALUE else { return nil }
            defer { CloseHandle(file) }
            var info = BY_HANDLE_FILE_INFORMATION()
            var basic = FILE_BASIC_INFO()
            guard GetFileType(file) == FILE_TYPE_DISK, GetFileInformationByHandle(file, &info),
                  info.dwFileAttributes & DWORD(FILE_ATTRIBUTE_REPARSE_POINT) == 0,
                  GetFileInformationByHandleEx(file, FileBasicInfo, &basic, DWORD(MemoryLayout<FILE_BASIC_INFO>.size))
            else { return nil }
            st_dev = info.dwVolumeSerialNumber
            st_ino = UInt64(info.nFileIndexHigh) << 32 | UInt64(info.nFileIndexLow)
            st_size = Int64(info.nFileSizeHigh) << 32 | Int64(info.nFileSizeLow)
            st_mode = info.dwFileAttributes
            st_mtimespec = Time(basic.LastWriteTime.QuadPart)
            st_ctimespec = Time(basic.ChangeTime.QuadPart)
            st_birthtimespec = Time(basic.CreationTime.QuadPart)
        }
    }
// swiftlint:enable identifier_name
#else
    import Foundation

    typealias CargoFileStatus = stat
#endif
