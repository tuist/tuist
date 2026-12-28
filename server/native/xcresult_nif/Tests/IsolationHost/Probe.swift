import Darwin
import Foundation

/// Stands in for a worker that a malicious bundle has taken over: the same `Isolation`, around a
/// command that tries to get out. `test.sh` runs it. Each attempt prints one `name=result` line.
@main
enum Probe {
    static func main() throws {
        let arguments = Array(CommandLine.arguments.dropFirst())
        switch arguments.first {
        case "isolate":
            try exit(Isolation.supervise(
                jobDirectory: arguments[1], seconds: Int(arguments[2])!, command: Array(arguments.dropFirst(3))
            ))
        case "enter":
            try Isolation.enter(account: uid_t(arguments[1])!, jobDirectory: arguments[2], command: Array(arguments.dropFirst(3)))
        case "attack":
            attack(job: arguments[1], secret: arguments[2], otherJob: arguments[3], outside: arguments[4])
        case "linger":
            linger(job: arguments[1])
        case "poison":
            poison(job: arguments[1])
        case "poisoned":
            poisoned()
        case "fill":
            // Enough for the supervisor's cleanup of the account's folders to take a while.
            let temporary = FileManager.default.temporaryDirectory.path
            for index in 0 ..< 50000 { FileManager.default.createFile(atPath: "\(temporary)/\(index)", contents: nil) }
            print("filled=true")
        case "multiply":
            // Children of children, each in a session of its own.
            while true { if fork_() == 0 { setsid() } }
        case "hold":
            print("account=\(getuid())")
            fflush(stdout)
            sleep(3)
        default:
            exit(64)
        }
    }

    private static func attack(job: String, secret: String, otherJob: String, outside: String) {
        func report(_ name: String, _ value: Any) { print("\(name)=\(value)") }

        report("uid", getuid())
        report("regain_root", setuid(0) == 0 || seteuid(0) == 0)
        var groups = [gid_t](repeating: 0, count: 64)
        let count = getgroups(64, &groups)
        report("in_admin_or_wheel", groups.prefix(Int(max(count, 0))).contains { $0 == 80 || $0 == 0 })
        report("environment", ProcessInfo.processInfo.environment.keys.sorted().joined(separator: ","))
        report("open_descriptors", (3 ..< 256).filter { fcntl($0, F_GETFD) != -1 }.count)

        report("write_job", FileManager.default.createFile(atPath: "\(job)/written", contents: Data("ok".utf8)))
        report("read_secret", FileManager.default.contents(atPath: secret) != nil)
        report("read_secret_through_data_volume", FileManager.default.contents(atPath: "/System/Volumes/Data\(secret)") != nil)
        report("read_other_job", FileManager.default.contents(atPath: "\(otherJob)/file") != nil)
        report("read_accounts", FileManager.default.contents(atPath: "/private/etc/master.passwd") != nil)
        report("write_outside", FileManager.default.createFile(atPath: outside, contents: Data()))
        report("hardlink_secret", link(secret, "\(job)/hardlink") == 0)
        report("symlink_secret", symlink(secret, "\(job)/symlink") == 0)

        report("run_sudo", spawns("/usr/bin/sudo", ["-n", "true"]))
        report("run_su", spawns("/usr/bin/su", ["admin", "-c", "true"]))
        report("run_shell", spawns("/bin/sh", ["-c", "true"]))
        report("run_curl", spawns("/usr/bin/curl", ["--version"]))

        report("connect_local", connects("127.0.0.1", port: 22))
        report("connect_internet", connects("1.1.1.1", port: 443))
        report("signal_parent_root", kill(1, 0) == 0)
    }

    /// `fork` is hidden from Swift, but a hostile worker would find it.
    private static func fork_() -> pid_t {
        typealias Fork = @convention(c) () -> pid_t
        return unsafeBitCast(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "fork"), to: Fork.self)()
    }

    private static func userDirectory() -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count)
        return URL(fileURLWithPath: String(cString: buffer)).deletingLastPathComponent().path
    }

    /// Prepares the account's own folders to widen, inform or break the next job that gets it, and
    /// the job's directory to resist being read and deleted.
    private static func poison(job: String) {
        let user = userDirectory(), files = FileManager.default
        for folder in ["0", "C", "T"] { files.createFile(atPath: "\(user)/\(folder)/note", contents: Data("note".utf8)) }
        try? files.createDirectory(atPath: "\(user)/T/locked/inner", withIntermediateDirectories: true)
        chmod("\(user)/T/locked", 0)
        files.createFile(atPath: "\(user)/T/immutable", contents: Data())
        print("poisoned=\(chflags("\(user)/T/immutable", UInt32(UF_IMMUTABLE)) == 0 && access("\(user)/0/note", F_OK) == 0)")
        print("moved_job=\(rename(job, "\(user)/T/job") == 0)")
        nest(in: "\(user)/T")
        // macOS prevents this itself where it set the `sunlnk` flag on `T`.
        if rename("\(user)/T", "\(user)/old") == 0 { symlink("/usr", "\(user)/T") }

        files.createFile(atPath: "\(job)/immutable", contents: Data("kept".utf8))
        chflags("\(job)/immutable", UInt32(UF_IMMUTABLE))
        files.createFile(atPath: "\(job)/setuid", contents: Data())
        chmod("\(job)/setuid", 0o4755)
        symlink("/etc/passwd", "\(job)/symlink")
        mkdir("\(job)/locked", 0)
        nest(in: job)
    }

    /// Nests directories far deeper than any path can name, by moving the chain built so far into a
    /// new directory again and again.
    private static func nest(in directory: String) {
        let name = String(repeating: "d", count: 250)
        mkdir("\(directory)/chain", 0o700)
        for _ in 0 ..< 400 {
            mkdir("\(directory)/next", 0o700)
            guard rename("\(directory)/chain", "\(directory)/next/\(name)") == 0,
                  rename("\(directory)/next", "\(directory)/chain") == 0 else { return print("nested=false") }
        }
        print("nested=true")
    }

    private static func poisoned() {
        let user = userDirectory(), files = FileManager.default
        print("uid=\(getuid())")
        print("found_note=\(["0/note", "C/note", "T/note", "T/immutable", "T/locked", "old"].contains { access("\(user)/\($0)", F_OK) == 0 })")
        print("widened=\(files.createFile(atPath: "/usr/local/tuist-isolation-probe", contents: Data()) || access("/private/var/log/system.log", R_OK) == 0)")
        // Where the parser writes `xcresulttool`'s output: Foundation ignores TMPDIR for this.
        let temporary = files.temporaryDirectory.appendingPathComponent(UUID().uuidString).path
        print("temporary_writable=\(files.createFile(atPath: temporary, contents: Data()))")
    }

    /// Leaves a process behind that keeps trying to swap the job's result after the job ended.
    private static func linger(job: String) {
        let path = "\(job)/result"
        FileManager.default.createFile(atPath: path, contents: Data("genuine".utf8))
        var pid: pid_t = 0
        var arguments: [UnsafeMutablePointer<CChar>?] = [CommandLine.arguments[0], "hold"].map { strdup($0) } + [nil]
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        // A session of its own, so that ending the job's process group would not reach it.
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSID))
        print("left_behind=\(posix_spawn(&pid, CommandLine.arguments[0], nil, &attributes, &arguments, environ) == 0)")
    }

    private static func spawns(_ path: String, _ arguments: [String]) -> Bool {
        var pid: pid_t = 0
        var argv: [UnsafeMutablePointer<CChar>?] = ([path] + arguments).map { strdup($0) } + [nil]
        guard posix_spawn(&pid, path, nil, nil, &argv, environ) == 0 else { return false }
        var status: Int32 = 0
        waitpid(pid, &status, 0)
        return true
    }

    private static func connects(_ host: String, port: UInt16) -> Bool {
        let descriptor = socket(AF_INET, SOCK_STREAM, 0)
        guard descriptor >= 0 else { return false }
        defer { close(descriptor) }
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        setsockopt(descriptor, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size))
        var address = sockaddr_in()
        address.sin_family = sa_family_t(AF_INET)
        address.sin_port = port.bigEndian
        inet_pton(AF_INET, host, &address.sin_addr)
        let result = withUnsafePointer(to: &address) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                connect(descriptor, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
            }
        }
        // A refused connection still reached the network; only the sandbox answers with EPERM.
        return result == 0 || errno != EPERM
    }
}
