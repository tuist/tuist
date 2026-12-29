import Darwin
import Foundation

/// Runs one command of this executable on a customer's upload where it can do no harm: with an
/// empty environment, in a sandbox without network that reads and writes only the job's directory,
/// and, when started as root, as an account of its own.
///
/// It takes three processes. The supervisor (`isolate`) keeps the caller's privileges and never
/// opens the upload. It starts `enter`, which gives the privileges up for good and becomes
/// `sandbox-exec`, which runs the command that opens the upload.
enum Isolation {
    /// Accounts are numbered from here, one per job running at once. macOS keeps a per-account
    /// temporary directory that Xcode's tools need, so two jobs must never share an account.
    private static let firstAccount: uid_t = 480
    private static let accountCount: uid_t = 16
    private static let lockDirectory = "/var/run/tuist-xcresult"

    enum Failure: Error, CustomStringConvertible {
        case system(String, Int32)
        case command(String, Int32)
        case noFreeAccount
        case invalidPath(String)

        var description: String {
            switch self {
            case let .system(call, code): return "\(call) failed: \(String(cString: strerror(code)))"
            case let .command(command, status): return "\(command) exited with \(status)"
            case .noFreeAccount: return "every isolated account is in use"
            case let .invalidPath(path): return "\(path) cannot be named in a sandbox profile"
            }
        }
    }

    // MARK: - Supervisor

    /// What `isolate` exits with when `command` neither succeeded (0) nor described its failure (1).
    /// After any other status than these five, a killed supervisor's included, the command may still
    /// be running, and nothing in the job's directory is safe to open or delete.
    enum Status {
        /// The command never started.
        static let refused: Int32 = 69
        /// The command was stopped because its time was up.
        static let timedOut: Int32 = 124
        /// The command crashed or could not enter the sandbox. The log in the job's directory says why.
        static let crashed: Int32 = 125
    }

    /// Runs `command` isolated for at most `seconds`. Returns once none of its processes is left and
    /// the job's directory belongs to the caller again, with 0, 1 or a `Status`.
    static func supervise(jobDirectory: String, seconds: Int, command: [String]) throws -> Int32 {
        let stop = Stop()
        defer { withExtendedLifetime(stop) {} }
        let account: uid_t?, lock: Int32, log: Int32, job: String
        do {
            job = try resolved(jobDirectory)
            guard chmod(job, 0o700) == 0 else { throw Failure.system("chmod", errno) }
            log = try createLog(in: job)
            // Without root there are no accounts to switch to, as on a developer's Mac. The sandbox
            // and the empty environment still apply.
            if geteuid() == 0 {
                let claimed = try claimAccount()
                (account, lock) = (claimed.0, claimed.1)
                try system("/usr/sbin/chown", ["-RhP", "\(claimed.0):\(claimed.0)", job])
            } else {
                (account, lock) = (nil, -1)
            }
        } catch {
            FileHandle.standardError.write(Data("xcresult-worker: \(error)\n".utf8))
            return Status.refused
        }
        defer {
            close(log)
            if lock >= 0 { close(lock) }
        }

        let status = try run(
            enter(job: job, account: account ?? getuid(), command: command), log: log, stop: stop, account: account, seconds: seconds
        )
        // The caller reads the results as root. Nothing may be able to swap them by then.
        if let account { try killProcesses(of: account) }
        if ![0, 1, Status.timedOut].contains(status) {
            // The command may have filled the disk, on which `write(_:)` would trap before the cleanup.
            try? FileHandle(fileDescriptor: log).write(contentsOf: Data("xcresult-worker: ended with status \(status)\n".utf8))
        }
        try reclaim(job, owner: geteuid())
        // The next job to claim the account insists on this; here it only frees the disk early.
        if let account { try? removeUserDirectories(of: account) }
        return [0, 1, Status.timedOut].contains(status) ? status : Status.crashed
    }

    /// Ends the isolated command early, on SIGTERM or when its time is up. Everything happens on one
    /// queue, so that once `ended` returns, nothing is killed any more: the account may be the next
    /// job's by then.
    private final class Stop: @unchecked Sendable {
        private let queue = DispatchQueue(label: "dev.tuist.xcresult-worker.stop")
        private var sources: [any DispatchSourceProtocol] = []
        private var command: (pid: pid_t, account: uid_t?)?
        private var stopped = false
        private var expired = false

        init() {
            signal(SIGTERM, SIG_IGN)
            let termination = DispatchSource.makeSignalSource(signal: SIGTERM, queue: queue)
            termination.setEventHandler { [weak self] in self?.stop() }
            termination.resume()
            sources.append(termination)
        }

        func started(_ pid: pid_t, account: uid_t?, seconds: Int) {
            queue.sync {
                command = (pid, account)
                if stopped { return stop() }
                let timer = DispatchSource.makeTimerSource(queue: queue)
                timer.schedule(deadline: .now() + .seconds(seconds))
                timer.setEventHandler { [weak self] in
                    guard let self, command != nil else { return }
                    expired = true
                    stop()
                }
                timer.resume()
                sources.append(timer)
            }
        }

        /// Returns whether the command's time was up.
        func ended() -> Bool {
            queue.sync {
                command = nil
                return expired
            }
        }

        private func stop() {
            stopped = true
            guard let command else { return }
            if let account = command.account { try? killProcesses(of: account) } else { kill(-command.pid, SIGKILL) }
        }
    }

    /// The command's output goes to a file: collected by the caller, an endless one would fill its
    /// memory.
    private static func createLog(in job: String) throws -> Int32 {
        let path = "\(job)/xcresult-worker.log"
        unlink(path)
        let log = open(path, O_CREAT | O_EXCL | O_WRONLY | O_APPEND | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard log >= 0 else { throw Failure.system("open", errno) }
        return log
    }

    /// Gives everything in `directory` to `owner`, readable and deletable whatever the command did to
    /// prevent that, and leaves only directories and files that exist nowhere else. A link would
    /// lead the caller, who may read everything, to a file outside it.
    private static func reclaim(_ directory: String, owner: uid_t) throws {
        while try reclaimOnce(directory, owner: owner) {}
    }

    /// `fts`, and with it `rm`, gives up on paths of 64 KiB. Directories nested deeper than this are
    /// moved up to `directory` for another pass.
    private static let maximumPathLength = 30000

    /// Returns whether it moved a directory it has yet to visit.
    private static func reclaimOnce(_ directory: String, owner: uid_t) throws -> Bool {
        var paths: [UnsafeMutablePointer<CChar>?] = [strdup(directory), nil]
        defer { free(paths[0]) }
        // Without FTS_NOCHDIR, which could not follow a tree deeper than PATH_MAX.
        guard let tree = fts_open(&paths, FTS_PHYSICAL | FTS_XDEV, nil) else {
            throw Failure.system("fts_open", errno)
        }
        defer { fts_close(tree) }
        var moved = false
        errno = 0
        while let entry = fts_read(tree) {
            let kind = Int32(entry.pointee.fts_info), path = entry.pointee.fts_accpath!
            switch kind {
            case FTS_DP:
                break
            case FTS_DNR, FTS_ERR, FTS_NS:
                throw Failure.system("reading \(directory)", entry.pointee.fts_errno)
            default:
                guard lchflags(path, 0) == 0 else { throw Failure.system("lchflags", errno) }
                guard kind == FTS_D || (kind == FTS_F && entry.pointee.fts_statp.pointee.st_nlink == 1) else {
                    guard unlink(path) == 0 else { throw Failure.system("unlink", errno) }
                    break
                }
                guard lchown(path, owner, owner == 0 ? 0 : getgid()) == 0 else { throw Failure.system("lchown", errno) }
                guard chmod(path, kind == FTS_D ? 0o700 : 0o600) == 0 else { throw Failure.system("chmod", errno) }
                if kind == FTS_D, Int(entry.pointee.fts_pathlen) > maximumPathLength {
                    guard rename(path, "\(directory)/deep-\(UUID().uuidString)") == 0 else {
                        throw Failure.system("rename", errno)
                    }
                    fts_set(tree, entry, FTS_SKIP)
                    moved = true
                }
            }
            errno = 0
        }
        guard errno == 0 else { throw Failure.system("fts_read", errno) }
        return moved
    }

    private static func enter(job: String, account: uid_t, command: [String]) throws -> [String] {
        try [executablePath(), "enter", String(account), job] + command
    }

    /// Holds the lock of the first account that no other job uses and that could be emptied of what
    /// earlier jobs left, creating the account if needed. The lock goes with the supervisor's file
    /// descriptor, however the supervisor ends.
    private static func claimAccount() throws -> (uid_t, Int32) {
        if mkdir(lockDirectory, 0o700) != 0, errno != EEXIST { throw Failure.system("mkdir", errno) }
        var failure: any Error = Failure.noFreeAccount
        for account in firstAccount ..< firstAccount + accountCount {
            let lock = open("\(lockDirectory)/\(account).lock", O_CREAT | O_RDWR | O_CLOEXEC | O_NOFOLLOW, 0o600)
            guard lock >= 0 else { throw Failure.system("open", errno) }
            if flock(lock, LOCK_EX | LOCK_NB) == 0 {
                do {
                    try createAccount(account)
                    try killProcesses(of: account)
                    try removeUserDirectories(of: account)
                    return (account, lock)
                } catch {
                    FileHandle.standardError.write(Data("xcresult-worker: skipping account \(account): \(error)\n".utf8))
                    failure = error
                }
            }
            close(lock)
        }
        throw failure
    }

    /// Deletes the account's folders under `/var/folders`, which macOS creates again when needed.
    /// They are found by owner: what is inside them is up to the job that had the account.
    private static func removeUserDirectories(of account: uid_t) throws {
        let files = FileManager.default, root = "/private/var/folders"
        for group in try files.contentsOfDirectory(atPath: root) {
            for name in (try? files.contentsOfDirectory(atPath: "\(root)/\(group)")) ?? [] {
                let path = "\(root)/\(group)/\(name)"
                var information = stat()
                guard lstat(path, &information) == 0, information.st_uid == account else { continue }
                // Still the account's until it is gone: a folder given to root and then not deleted,
                // because the removal failed or the supervisor was killed, would no longer be found
                // here, and macOS would keep handing it to the account, which can no longer write
                // to its own `T`.
                try reclaim(path, owner: account)
                try system("/bin/rm", ["-rf", path])
            }
        }
    }

    /// `sips` and `xccov` hang under a user id without an account, so each id gets a hidden one
    /// that has no password, shell or home.
    private static func createAccount(_ account: uid_t) throws {
        let name = "_tuistxcresult\(account)"
        if let existing = getpwuid(account) {
            guard String(cString: existing.pointee.pw_name) == name else { throw Failure.noFreeAccount }
            return
        }
        let group = "/Groups/\(name)", user = "/Users/\(name)"
        try system("/usr/bin/dscl", [".", "-create", group, "PrimaryGroupID", "\(account)"])
        for (key, value) in [
            ("PrimaryGroupID", "\(account)"), ("UserShell", "/usr/bin/false"), ("NFSHomeDirectory", "/var/empty"),
            ("IsHidden", "1"), ("Password", "*"), ("UniqueID", "\(account)"),
        ] {
            try system("/usr/bin/dscl", [".", "-create", user, key, value])
        }
    }

    private static func killProcesses(of account: uid_t) throws {
        var emptyPasses = 0
        for _ in 0 ..< 200 {
            // Stopped first, so that they cannot start new ones faster than they are killed.
            _ = try run(["/usr/bin/pkill", "-STOP", "-U", "\(account)"])
            // pkill exits with 1 when no process matched.
            let status = try run(["/usr/bin/pkill", "-KILL", "-U", "\(account)"])
            guard status == 0 || status == 1 else { throw Failure.command("pkill", status) }
            emptyPasses = status == 1 ? emptyPasses + 1 : 0
            if emptyPasses == 2 { return }
            usleep(20000)
        }
        throw Failure.command("pkill", 0)
    }

    private static func system(_ executable: String, _ arguments: [String]) throws {
        let status = try run([executable] + arguments)
        guard status == 0 else { throw Failure.command(executable, status) }
    }

    /// Runs a command with an empty environment. With a `log`, that is all it can write to, and
    /// `stop` ends it, after `seconds` at the latest.
    private static func run(
        _ command: [String], log: Int32? = nil, stop: Stop? = nil, account: uid_t? = nil, seconds: Int = 0
    ) throws -> Int32 {
        var pid: pid_t = 0
        var arguments: [UnsafeMutablePointer<CChar>?] = command.map { strdup($0) } + [nil]
        defer { arguments.forEach { free($0) } }
        var environment: [UnsafeMutablePointer<CChar>?] = [nil]

        // Only the standard streams reach the command: the caller may hold sockets and files open.
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        defer { posix_spawnattr_destroy(&attributes) }
        var actions: posix_spawn_file_actions_t?
        posix_spawn_file_actions_init(&actions)
        defer { posix_spawn_file_actions_destroy(&actions) }
        // Erlang ignores SIGCHLD, which a child inherits and which would lose exit statuses.
        var defaults = sigset_t()
        sigfillset(&defaults)
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setpgroup(&attributes, 0)
        posix_spawnattr_setflags(
            &attributes, Int16(POSIX_SPAWN_CLOEXEC_DEFAULT | POSIX_SPAWN_SETSIGDEF | POSIX_SPAWN_SETPGROUP)
        )
        if let log {
            posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0)
            posix_spawn_file_actions_adddup2(&actions, log, STDOUT_FILENO)
            posix_spawn_file_actions_adddup2(&actions, log, STDERR_FILENO)
        } else {
            for stream in [STDIN_FILENO, STDOUT_FILENO, STDERR_FILENO] {
                posix_spawn_file_actions_addinherit_np(&actions, stream)
            }
        }

        let result = posix_spawn(&pid, command[0], &actions, &attributes, &arguments, &environment)
        guard result == 0 else { throw Failure.system("posix_spawn \(command[0])", result) }

        stop?.started(pid, account: account, seconds: seconds)
        var status: Int32 = 0
        while waitpid(pid, &status, 0) == -1 {
            guard errno == EINTR else { throw Failure.system("waitpid", errno) }
        }
        if stop?.ended() == true { return Status.timedOut }
        let signalNumber = status & 0x7F
        return signalNumber == 0 ? (status >> 8) & 0xFF : 128 + signalNumber
    }

    // MARK: - Entering

    /// Gives up every privilege, then replaces this process with the sandboxed command.
    static func enter(account: uid_t, jobDirectory: String, command: [String]) throws -> Never {
        let job = try resolved(jobDirectory)
        if geteuid() == 0 {
            // The groups go first: root's include `admin`, which can read the processor's secrets.
            var groups = [gid_t(account)]
            guard setgroups(1, &groups) == 0 else { throw Failure.system("setgroups", errno) }
            guard setgid(gid_t(account)) == 0 else { throw Failure.system("setgid", errno) }
            guard setuid(account) == 0 else { throw Failure.system("setuid", errno) }
            // Enough for the parser's tools, and few enough to kill faster than they multiply.
            var processes = rlimit(rlim_cur: 128, rlim_max: 128)
            guard setrlimit(RLIMIT_NPROC, &processes) == 0 else { throw Failure.system("setrlimit", errno) }
            // Regaining root has to be impossible, not merely unlikely.
            guard setuid(0) == -1, geteuid() == account, getegid() == gid_t(account) else {
                throw Failure.system("dropping privileges", EPERM)
            }
        }

        let userDirectory = try userDirectory()
        let developer = try resolved(developerDirectory())
        let temporary = "\(job)/tmp", home = "\(job)/home"
        for directory in [temporary, home] where mkdir(directory, 0o700) != 0 && errno != EEXIST {
            throw Failure.system("mkdir", errno)
        }
        guard chdir(job) == 0 else { throw Failure.system("chdir", errno) }

        let worker = try executablePath()
        let sandboxed = try ["/usr/bin/sandbox-exec", "-p", profile(
            job: job, userDirectory: userDirectory, developer: developer, worker: worker
        ), worker] + command
        let variables: [String] = [
            "PATH=/usr/bin:/bin", "LANG=en_US.UTF-8", "HOME=\(home)", "CFFIXED_USER_HOME=\(home)",
            "TMPDIR=\(temporary)", "DEVELOPER_DIR=\(developer)",
        ]
        var arguments: [UnsafeMutablePointer<CChar>?] = sandboxed.map { strdup($0) } + [nil]
        var environment: [UnsafeMutablePointer<CChar>?] = variables.map { strdup($0) } + [nil]
        execve(sandboxed[0], &arguments, &environment)
        throw Failure.system("execve", errno)
    }

    /// Everything not listed is refused, network included. The only programs that may start are the
    /// ones the parser needs: `/usr/bin` as a whole would include `sudo` and `su`.
    static func profile(job: String, userDirectory: String, developer: String, worker: String) throws -> String {
        let xcode = URL(fileURLWithPath: developer).deletingLastPathComponent().path
        let release = URL(fileURLWithPath: worker).deletingLastPathComponent().path
        let (job, user, xcodePath) = try (quoted(job), quoted(userDirectory), quoted(xcode))
        return try """
        (version 1)
        (deny default)
        (import "system.sb")
        ; trustd fetches certificates from addresses its caller chooses, which is a way out.
        (deny mach-lookup (global-name "com.apple.trustd") (global-name "com.apple.trustd.agent"))
        (allow process-fork)
        ; The parser starts each tool suspended, then resumes it, and kills one that runs too long.
        (allow signal (target same-sandbox))
        (allow process-exec
            (literal \(quoted(worker)))
            (literal \(quoted("\(developer)/usr/bin/xcresulttool")))
            (literal \(quoted("\(developer)/usr/bin/xccov")))
            (literal "/usr/bin/sips"))
        (allow file-read-metadata)
        (allow file-read*
            (literal "/") (subpath "/usr") (subpath "/System") (subpath "/Library/Apple")
            (subpath "/Library/Developer") (subpath \(quoted(release))) (subpath \(xcodePath))
            (subpath \(job)) (subpath \(user)))
        (allow file-map-executable
            (subpath "/usr") (subpath "/System") (subpath "/Library/Developer")
            (subpath \(quoted(release))) (subpath \(xcodePath)))
        (allow file-write* (subpath \(job)) (subpath \(user)) (literal "/dev/null"))
        ; What is in the directory, but not the directory: the caller moves it away from a command it
        ; cannot stop, which must not put another in its place.
        (deny file-write* (literal \(job)))
        (allow user-preference-read)
        (allow sysctl-read)
        (deny network*)
        """
    }

    // MARK: - Paths

    private static func quoted(_ path: String) throws -> String {
        guard path.hasPrefix("/"), !path.contains(where: { $0 == "\"" || $0 == "\\" || $0.isNewline }) else {
            throw Failure.invalidPath(path)
        }
        return "\"\(path)\""
    }

    /// Sandbox rules match resolved paths, and `/var` and `/tmp` are links.
    private static func resolved(_ path: String) throws -> String {
        guard let pointer = realpath(path, nil) else { throw Failure.system("realpath \(path)", errno) }
        defer { free(pointer) }
        return String(cString: pointer)
    }

    private static func executablePath() throws -> String {
        var size = UInt32(PATH_MAX)
        var buffer = [CChar](repeating: 0, count: Int(size))
        guard _NSGetExecutablePath(&buffer, &size) == 0 else { throw Failure.system("_NSGetExecutablePath", ENAMETOOLONG) }
        return try resolved(String(cString: buffer))
    }

    /// The directory `xcode-select` points at. `xcrun` would also find the tools, but it hangs for
    /// an account that has never logged in.
    private static func developerDirectory() -> String {
        let selected = "/var/db/xcode_select_link"
        return access(selected, F_OK) == 0 ? selected : "/Applications/Xcode.app/Contents/Developer"
    }

    private static func userDirectory() throws -> String {
        var buffer = [CChar](repeating: 0, count: Int(PATH_MAX))
        guard confstr(_CS_DARWIN_USER_TEMP_DIR, &buffer, buffer.count) > 0 else { throw Failure.system("confstr", errno) }
        // The parent of `T`, by name, and nowhere but where macOS keeps these folders: the sandbox
        // opens this path, so it must not widen to `/private/var`, where `confstr` falls back to.
        let path = try resolved(URL(fileURLWithPath: String(cString: buffer)).deletingLastPathComponent().path)
        guard path.hasPrefix("/private/var/folders/"), path.split(separator: "/").count == 5 else {
            throw Failure.invalidPath(path)
        }
        return path
    }
}
