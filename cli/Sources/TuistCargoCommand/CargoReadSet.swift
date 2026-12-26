#if canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif
import Foundation
import TuistREAPI

/// What a recorded run was seen reading, with machine-specific roots relocated. Entries are found in two steps, as blaze
/// keeps build-script runs: a declared key names the read set of an earlier run, and that set's current contents form
/// the key of its outputs. A run that read the same inputs with the same contents is the same run.
struct CargoReadSet: Codable, Equatable {
    struct Entry: Codable, Hashable {
        /// `path` (a file read, looked up or found absent), `listing` (a directory listed), `env` (a variable read) or
        /// `environment` (the whole environment read).
        let kind: String
        let name: String
    }

    var entries: [Entry]

    static let maximumEntries = 20000
    /// Files under `/proc/self` that describe the process reading them, as Rust's standard library and allocators
    /// read them to size thread pools, and the cgroup limits and CPUs they consult for the same. Their times are always
    /// now.
    static let processStatus = ["auxv", "cgroup", "cmdline", "exe", "limits", "maps", "mountinfo", "stat", "statm", "status"]
    static let processLimits = ["/sys/fs/cgroup/", "/sys/devices/system/cpu/"]

    /// The path below a process's own directory in `/proc` (`/proc/self`, `/proc/thread-self` or `/proc/<pid>`), which
    /// names something different in every process: evaluated again by this one, it would key what this process sees.
    static func processFile(_ path: String) -> String? {
        let components = path.split(separator: "/", omittingEmptySubsequences: false)
        guard components.count >= 3, components[0].isEmpty, components[1] == "proc" else { return nil }
        let process = components[2]
        guard process == "self" || process == "thread-self" || (!process.isEmpty && process.allSatisfy(\.isNumber))
        else { return nil }
        return components.dropFirst(3).joined(separator: "/")
    }

    /// Parses a recorder log. `nil` when the run cannot be cached: a child process that did not load the recorder
    /// (other than an allowed one, such as the system linker), a network connection, a write outside `allowedWrites`,
    /// an event the recorder could not represent, or too many inputs.
    static func parse(
        log: URL, relocation: CargoRelocation, excludedRoots: [String], targetDirectory: String?,
        keepsLinkedLibraries: Bool = false, allowedWrites: [String], allowedSpawn: (String) -> Bool = { _ in false },
        keyedEnvironment: (String) -> Bool, explain: (String) -> Void = { _ in }
    ) -> CargoReadSet? {
        guard let text = try? String(contentsOf: log, encoding: .utf8) else { return nil }
        var unrecorded: [String] = []
        var processes = 0
        var spawns = 0
        var environReads: [String: Int] = [:]
        var passedThrough: [String: Int] = [:]
        var written: Set<String> = []
        var observed: [(kind: Character, path: String)] = []
        var variables: Set<String> = []
        func within(_ path: String, _ roots: [String]) -> Bool {
            roots.contains { path == $0 || path.hasPrefix($0 + "/") }
        }
        var commands: Set<Entry> = []
        // Processes of query programs and tools that loaded the recorder, such as a Homebrew `git` or swiftly's
        // `swiftc`, and their children: what they print or produce is keyed, so their own events, including the
        // programs they start, are not the run's. Without SIP every program loads the recorder: `/usr/bin/ar` runs
        // Xcode's `ar`, which runs `ranlib`.
        var queryProcesses: Set<String> = []
        // Children of those processes. A forked child logs its `execve` before the program it starts says whose
        // child it is, so an attempt of one is dropped once that is known.
        var queryChildren: Set<String> = []
        // The index files of working trees a keyed git query asked about.
        var queriedIndexes: Set<String> = []
        var counted: Set<String> = []
        var attempts: [String: String] = [:]
        var programs: [String: String] = [:]
        // Processes that loaded the recorder and have not logged `F` yet: the recorder buffers events, so one that died
        // before writing them may have read more than the log says.
        var open: Set<String> = []
        func model(_ value: String) {
            let parts = value.split(separator: "\u{1f}", omittingEmptySubsequences: false).map(String.init)
            guard parts.count >= 4, !allowedSpawn(parts[0]) else { return }
            if let query = CargoQuery(parts) {
                commands.insert(Entry(kind: "command", name: query.relocated(relocation)))
                if let tree = query.gitWorkingTree { queriedIndexes.insert(standardized(tree) + "/.git/index") }
            } else if let tool = CargoTool(
                parts, writable: { within($0, allowedWrites) },
                written: { path in written.contains { $0 == path || $0.hasPrefix(path + "/") } }
            ) {
                commands.insert(Entry(kind: "tool", name: relocation.relative(tool.name)))
                observed += tool.inputs.map { ("R", $0) }
                written.formUnion(tool.outputs)
            } else {
                spawns += 1
                unrecorded.append(parts.dropFirst(3).joined(separator: " "))
            }
        }
        for line in text.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 2, omittingEmptySubsequences: false)
            guard fields.count == 3, let kind = fields[1].first, fields[1].count == 1 else {
                explain("unparsable event")
                return nil
            }
            let pid = String(fields[0])
            let value = String(fields[2])
            if kind == "F" {
                open.remove(pid)
                continue
            }
            if kind == "p", queryProcesses.contains(value) {
                queryProcesses.insert(pid)
                queryChildren.insert(pid)
                if counted.remove(pid) != nil { processes -= 1 }
                continue
            }
            if queryProcesses.contains(pid) { continue }
            switch kind {
            // An allowed program that loaded the recorder must not stand in for a child that did not.
            case "P":
                programs[pid] = value
                open.insert(pid)
                if CargoReadRecorder.modeledPrograms.contains(URL(fileURLWithPath: value).lastPathComponent) {
                    queryProcesses.insert(pid)
                } else if !allowedSpawn(value) { processes += 1; counted.insert(pid) }
            case "p": break
            case "Q": model(value)
            // An `execve` of a modeled program, as a forked child's `execvp` tries each `PATH` directory: `Z`
            // withdraws an attempt that failed, so only the last one stands.
            case "J": attempts[pid] = value
            case "Z":
                attempts[pid] = nil
                // A failed exec continues the program it sealed.
                if programs[pid] != nil { open.insert(pid) }
            case "X": if !allowedSpawn(value) { spawns += 1; unrecorded.append(value) }
            case "Y":
                if programs[pid] != nil { open.insert(pid) }
                if !allowedSpawn(value) {
                    spawns -= 1
                    if let last = unrecorded.lastIndex(of: value) { unrecorded.remove(at: last) }
                }
            case "x": passedThrough[pid, default: 0] += 1
            case "e": environReads[pid, default: 0] += 1
            case "E": variables.insert(value)
            case "W":
                let path = standardized(value)
                guard within(path, allowedWrites) || path.hasPrefix("/dev/") else {
                    explain("wrote \(path)")
                    return nil
                }
                written.insert(path)
            case "R", "S", "A", "D": observed.append((kind, standardized(value)))
            default:
                explain(kind == "N" ? "connected to \(value) from \(programs[pid] ?? "an unknown program")" :
                    "event \(kind) \(value)")
                return nil
            }
        }
        for (pid, attempt) in attempts.sorted(by: { $0.value < $1.value }) where !queryChildren.contains(pid) {
            model(attempt)
        }
        guard open.isEmpty else {
            let unfinished = open.compactMap { programs[$0] }.sorted().prefix(4)
            explain("has a recorded process that did not finish logging: " + unfinished.joined(separator: "; "))
            return nil
        }
        // Every process started must have loaded the recorder, the first one included.
        guard processes >= 1, processes >= spawns + 1 else {
            explain(
                "started \(spawns) programs but \(processes - 1) recorded processes, among: "
                    + unrecorded.prefix(8).joined(separator: "; ")
            )
            return nil
        }
        var entries = commands
        #if os(Linux)
            // Shells, `make` and interpreters take every variable they inherit from `environ`, which no call reveals,
            // and glibc reads its own (`LANG`, `TZ`, `POSIXLY_CORRECT`) without `getenv`. The run's own program is
            // rustc or a build script, which read variables through `getenv`; any program it starts may have read any.
            if processes > 1 { entries.insert(Entry(kind: "environment", name: "*")) }
        #endif
        for (pid, count) in environReads where count > passedThrough[pid, default: 0] {
            entries.insert(Entry(kind: "environment", name: "*"))
        }
        for name in variables where !keyedEnvironment(name) {
            entries.insert(Entry(kind: "env", name: name))
        }
        // Writable areas inside a root (the compiler's output directory) hold only this run's scratch files. A writable
        // area outside every root (the temporary directory) can still contain a root, such as a checkout under
        // `$TMPDIR`, whose files remain inputs.
        let rootPaths = relocation.roots.map(\.path)
        let scratch = allowedWrites.filter { within($0, rootPaths) }
        for (kind, path) in observed where !written.contains(path) {
            if within(path, excludedRoots) || within(path, scratch) { continue }
            // Devices are not inputs: rustc opens `/dev/null`, whose modification time changes whenever any process
            // writes to it, so keying it would refuse every run whose build output is discarded.
            if path.hasPrefix("/dev/") { continue }
            // Other `/proc` and `/sys` files, such as `/proc/cpuinfo`, stay inputs: their times keep a run that reads
            // them from being stored.
            if let file = Self.processFile(path) {
                if file == "environ" { entries.insert(Entry(kind: "environment", name: "*")); continue }
                if Self.processStatus.contains(file) || (kind == "D" && file == "fd") { continue }
                explain("read \(path)")
                return nil
            }
            if Self.processLimits.contains(where: { path.hasPrefix($0) }) { continue }
            // The index of a working tree the run asked git about: bat's `git_version!` reads `.git/index` through
            // `include_bytes!` only so Cargo reruns it when the tree changes, discarding the bytes, and embeds what git
            // printed, keyed above. The index holds each file's inode and times, so its bytes differ in every checkout
            // and keying them would bind the crate to one. Every other file under `.git` (`HEAD`, refs, logs) is
            // relocatable text a script can read instead of asking git, and stays keyed.
            if queriedIndexes.contains(path) { continue }
            if within(path, allowedWrites), !within(path, rootPaths) { continue }
            // Looking up `/` or a directory above a root says nothing a relocated key does not already hold.
            if path == "/" || relocation.roots.contains(where: { $0.path.hasPrefix(path + "/") }) { continue }
            if let targetDirectory, within(path, [targetDirectory]) {
                // Dependency rlibs and rmetas are named by the compiler's externs, keyed by content, and are written
                // concurrently by other compilers. A link instead reads every rlib of the closure whole, finished
                // before it starts, and copies native code bundled in them that their metadata does not reflect, so
                // those are keyed. Proc-macro libraries found through search paths are read whole and keyed too;
                // generated sources elsewhere in the target directory are inputs like any other file.
                let components = path.dropFirst(targetDirectory.count + 1).split(separator: "/")
                let pathExtension = URL(fileURLWithPath: path).pathExtension
                let linked = keepsLinkedLibraries && kind == "R" && pathExtension == "rlib"
                if !linked, kind != "R" || components.contains(".fingerprint") || components.contains("incremental")
                    || ["rlib", "rmeta", "d"].contains(pathExtension)
                    || (components.contains("deps") && !["dylib", "so"].contains(pathExtension)) { continue }
            }
            entries.insert(Entry(kind: kind == "D" ? "listing" : "path", name: relocation.relative(path)))
        }
        guard entries.count <= maximumEntries else {
            explain("read more than \(maximumEntries) inputs")
            return nil
        }
        return CargoReadSet(entries: entries.sorted { ($0.kind, $0.name) < ($1.kind, $1.name) })
    }

    /// Whether every recorded file is older than `date`: an input that changed while the run read it would key new
    /// content with old output.
    func unchanged(since date: Date, relocation: CargoRelocation) -> Bool {
        changedInput(since: date, relocation: relocation) == nil
    }

    /// The first recorded file that changed at or after `date`, if any.
    func changedInput(since date: Date, relocation: CargoRelocation) -> String? {
        let limit = date.timeIntervalSince1970
        return entries.first { entry in
            guard entry.kind == "path", let path = relocation.absolute(entry.name) else { return false }
            #if os(Windows)
                guard let value = CargoFileStatus(path) else { return true }
                let directory = value.directory
            #else
                var value = stat()
                guard stat(path, &value) == 0 else { return false }
                let directory = value.st_mode & S_IFMT == S_IFDIR
            #endif
            // A directory looked up is keyed only as a directory: entries created in it, as git does in `.git`, do
            // not change what the run saw, unless it is itself new, where the run may have seen something else.
            // Directories it listed are keyed by their listing.
            if directory, let born = Self.birth(of: path, status: value), born < limit {
                return false
            }
            #if os(Linux)
                let (changedTime, modifiedTime) = (value.st_ctim, value.st_mtim)
            #else
                let (changedTime, modifiedTime) = (value.st_ctimespec, value.st_mtimespec)
            #endif
            let changed = Double(changedTime.tv_sec) + Double(changedTime.tv_nsec) / 1e9
            let modified = Double(modifiedTime.tv_sec) + Double(modifiedTime.tv_nsec) / 1e9
            return max(changed, modified) >= limit
        }?.name
    }

    #if os(Linux)
        /// glibc's `statx`, which Swift does not import, for the birth time `stat` lacks.
        private static let statx = dlsym(UnsafeMutableRawPointer(bitPattern: 0), "statx").map {
            unsafeBitCast(
                $0, to: (@convention(c) (Int32, UnsafePointer<CChar>, Int32, UInt32, UnsafeMutableRawPointer) -> Int32).self
            )
        }
    #endif

    /// When `path` was created, if its file system records it.
    private static func birth(of path: String, status: CargoFileStatus) -> Double? {
        #if os(Linux)
            /// The kernel's `struct statx`: `stx_mask` first, `stx_btime` at byte 80.
            let birthTime: UInt32 = 0x800
            guard let statx else { return nil }
            let buffer = UnsafeMutableRawPointer.allocate(byteCount: 256, alignment: 8)
            defer { buffer.deallocate() }
            guard statx(AT_FDCWD, path, 0, birthTime, buffer) == 0, buffer.load(as: UInt32.self) & birthTime != 0
            else { return nil }
            return Double(buffer.load(fromByteOffset: 80, as: Int64.self))
                + Double(buffer.load(fromByteOffset: 88, as: UInt32.self)) / 1e9
        #else
            return Double(status.st_birthtimespec.tv_sec) + Double(status.st_birthtimespec.tv_nsec) / 1e9
        #endif
    }

    mutating func bind(_ roots: [CargoRelocation.Root]) {
        guard !roots.isEmpty else { return }
        entries = Set(entries + roots.map { Entry(kind: "root", name: $0.placeholder) })
            .sorted { ($0.kind, $0.name) < ($1.kind, $1.name) }
    }

    /// Adds variables the compiler's dep-info says the crate read (`env!`, `option_env!`).
    mutating func addEnvironmentDependencies(_ depInfo: String, keyedEnvironment: (String) -> Bool) {
        var all = Set(entries)
        for line in depInfo.split(separator: "\n") where line.hasPrefix("# env-dep:") {
            let name = String(line.dropFirst(10).prefix { $0 != "=" })
            if !keyedEnvironment(name) { all.insert(Entry(kind: "env", name: name)) }
        }
        entries = all.sorted { ($0.kind, $0.name) < ($1.kind, $1.name) }
    }

    /// The current state of every input, in order. Throws when an input cannot be read consistently.
    func evaluate(
        relocation: CargoRelocation, environment: [String: String], hasher: CargoInputHasher,
        volatileEnvironment: (String) -> Bool
    ) throws -> [String] {
        var result: [String] = []
        for entry in entries {
            switch entry.kind {
            case "env":
                result += ["env", entry.name, environment[entry.name].map { "=" + relocation.relative($0) } ?? "unset"]
            case "environment":
                result.append("environment")
                result += environment.filter { !volatileEnvironment($0.key) }.sorted { $0.key < $1.key }
                    .map { "\($0.key)=\(relocation.relative($0.value))" }
            case "root":
                result += ["root", entry.name, relocation.absolute(entry.name) ?? "unknown"]
            case "path", "listing":
                guard let path = relocation.absolute(entry.name) else { throw CargoCacheInvocation.CacheError.unsupported }
                result += [entry.kind, entry.name, try state(of: path, listing: entry.kind == "listing", hasher: hasher)]
            case "tool":
                guard let name = relocation.absolute(entry.name) else { throw CargoCacheInvocation.CacheError.unsupported }
                result += ["tool", entry.name, try CargoTool.identity(name, environment: environment, relocation: relocation)]
            case "command":
                guard let query = CargoQuery(relocated: entry.name, relocation: relocation)
                else { throw CargoCacheInvocation.CacheError.unsupported }
                result += ["command", entry.name, try query.output(environment: environment, relocation: relocation)]
            default:
                throw CargoCacheInvocation.CacheError.unsupported
            }
        }
        return result
    }

    private func state(of path: String, listing: Bool, hasher: CargoInputHasher) throws -> String {
        #if os(Windows)
            guard let value = CargoFileStatus(path) else { return "absent" }
            let directory = value.directory
        #else
            var value = stat()
            guard stat(path, &value) == 0 else { return "absent" }
            let directory = value.st_mode & S_IFMT == S_IFDIR
            if !directory, value.st_mode & S_IFMT != S_IFREG { return "special:\(value.st_mode & S_IFMT)" }
        #endif
        if directory {
            guard listing else { return "directory" }
            let names = try FileManager.default.contentsOfDirectory(atPath: path).sorted()
            return "listing:" + REAPI.digest(Data(names.joined(separator: "\n").utf8)).hash
        }
        let digest = try hasher.digest(Self.resolved(path), shared: true)
        return "file:\(digest.hash):\(digest.sizeBytes)"
    }

    /// The file an existing path names. A key evaluates every recorded input, and on Linux Foundation resolves links
    /// one component at a time, which `realpath` does several times faster.
    private static func resolved(_ path: String) -> URL {
        #if os(Linux)
            if let real = realpath(path, nil) {
                defer { free(real) }
                return URL(fileURLWithPath: String(cString: real), isDirectory: false)
            }
        #endif
        return URL(fileURLWithPath: path, isDirectory: false).resolvingSymlinksInPath()
    }

    private static func standardized(_ path: String) -> String {
        CargoRelocation.canonical(path)
    }
}

/// Maps a declared key to the read set of a run with that key, locally and through the shared REAPI cache.
struct CargoReadIndex {
    let root: URL
    let declaredKey: REAPI.Digest
    let version: String
    /// The hook's environment, for the session journal.
    var environment: [String: String] = [:]

    private var command: Data {
        (try? REAPI.Command.with { $0.arguments = [version, "reads", declaredKey.hash, String(declaredKey.sizeBytes)] }
            .serializedData()) ?? Data()
    }

    private var action: Data {
        (try? REAPI.Action.with {
            $0.commandDigest = REAPI.digest(command)
            $0.inputRootDigest = REAPI.emptyBlob
        }.serializedData()) ?? Data()
    }

    private var relativePath: String { "reads/" + declaredKey.hash + ".json" }
    private var local: URL { root.appendingPathComponent(relativePath) }

    func get(remote: (any REAPICacheStoring)?) async -> CargoReadSet? {
        if let data = try? Data(contentsOf: local), let set = try? JSONDecoder().decode(CargoReadSet.self, from: data) {
            CargoCacheJournal.use(relativePath, environment: environment)
            return set
        }
        guard let remote,
              let result = try? await remote.actionResult(for: REAPI.digest(action)),
              result.exitCode == 0, let file = result.outputFiles.first, file.path == "reads.json",
              file.digest.sizeBytes <= 16_000_000
        else { return nil }
        let staging = root.appendingPathComponent("staging/" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        try? FileManager.default.createDirectory(at: staging.deletingLastPathComponent(), withIntermediateDirectories: true)
        guard (try? await remote.downloadBlobs([file.digest: staging]))?.available.contains(file.digest) == true,
              let data = try? Data(contentsOf: staging), REAPI.digest(data) == file.digest,
              let set = try? JSONDecoder().decode(CargoReadSet.self, from: data)
        else { return nil }
        try? CargoBlobStore.write(data, to: local)
        CargoCacheJournal.use(relativePath, environment: environment)
        return set
    }

    func put(_ set: CargoReadSet, remote: (any REAPICacheStoring)?, environment: [String: String]) async {
        guard let data = try? JSONEncoder().encode(set) else { return }
        try? CargoBlobStore.write(data, to: local)
        CargoCacheJournal.use(relativePath, environment: environment)
        guard let remote else { return }
        if let marker = CargoCacheSetup.readOnlyMarker(environment: environment),
           FileManager.default.fileExists(atPath: marker.path) { return }
        var result = REAPI.ActionResult()
        result.outputFiles = [.with { $0.path = "reads.json"; $0.digest = REAPI.digest(data) }]
        if CargoCacheJournal.defersPublication(environment) {
            var blobs = [REAPI.digest(data): local]
            for blob in [command, action, Data()] {
                let file = CargoBlobStore(root: root).path(REAPI.digest(blob))
                if (try? CargoBlobStore.write(blob, to: file)) != nil { blobs[REAPI.digest(blob)] = file }
            }
            if blobs.count == 4,
               CargoCacheJournal.deferPublication(result, for: REAPI.digest(action), blobs: blobs, environment: environment)
            { return }
        }
        let staging = root.appendingPathComponent("staging/" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: staging) }
        var blobs: [REAPI.Digest: URL] = [:]
        do {
            try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
            for (index, blob) in [data, command, action, Data()].enumerated() {
                let file = staging.appendingPathComponent("\(index)")
                try blob.write(to: file)
                blobs[REAPI.digest(blob)] = file
            }
            let upload = try await remote.uploadAvailableBlobs(blobs)
            guard upload.available.isSuperset(of: Set(blobs.keys)) else { return }
            try await remote.storeActionResult(result, for: REAPI.digest(action))
        } catch {}
    }
}
