import Foundation
import Synchronization
import TuistREAPI
#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// Rechecks file identities on every use; compiler and immutable artifact digests may be shared within a Cargo session.
final class CargoInputHasher {
    struct Identity: Codable, Equatable {
        let fields: [String]
        let precise: Bool
    }

    private struct Entry: Codable, Equatable {
        let identity: Identity
        let hash: String
        let size: Int64
    }

    /// The session's shared records as this process last read or wrote them. Compiler hooks are served from one
    /// process, so each record file is read once rather than decoded (and large inputs locked) on every lookup; the
    /// files remain for hooks in other processes and for records kept across sessions.
    private final class ProcessRecords: Sendable {
        private struct State {
            var files: [String: Entry] = [:]
            var trees: [String: [String: Entry]] = [:]
            /// Record directories of sessions whose hooks this process serves: their records live here only.
            var served: Set<String> = []
        }

        private let state = Mutex(State())

        func isServed(_ directory: URL) -> Bool {
            state.withLock { $0.served.contains(directory.path) }
        }

        /// Gives a served session the records kept under `source` (persistent toolchain records) as its own.
        func serve(_ directory: URL, seededFrom source: URL?) {
            state.withLock { state in
                state.served.insert(directory.path)
                guard let source else { return }
                let prefix = source.path + "/"
                for (path, entry) in state.files where path.hasPrefix(prefix) {
                    state.files[directory.path + "/" + path.dropFirst(prefix.count)] = entry
                }
                for (path, records) in state.trees where path.hasPrefix(prefix) {
                    state.trees[directory.path + "/" + path.dropFirst(prefix.count)] = records
                    // Hooks look toolchain files up one by one (a recorded compilation's compiler files, the sysroot
                    // files rustc read), not through the tree, so each record is a file record of the session too.
                    for (file, entry) in records {
                        let memo = directory.path + "/" + REAPI.digest(Data(file.utf8)).hash
                        if state.files[memo] == nil { state.files[memo] = entry }
                    }
                }
            }
        }

        func stopServing(_ directory: URL) {
            state.withLock { state in
                state.served.remove(directory.path)
                let prefix = directory.path + "/"
                state.files = state.files.filter { !$0.key.hasPrefix(prefix) }
                state.trees = state.trees.filter { !$0.key.hasPrefix(prefix) }
            }
        }

        func file(_ memo: URL) -> Entry? {
            state.withLock { $0.files[memo.path] }
        }

        func setFile(_ memo: URL, _ entry: Entry) { setFile(memo.path, entry) }

        func setFile(_ memo: String, _ entry: Entry) {
            state.withLock { $0.files[memo] = entry }
        }

        func tree(_ memo: URL) -> [String: Entry]? {
            state.withLock { $0.trees[memo.path] }
        }

        func setTree(_ memo: URL, _ records: [String: Entry]) {
            state.withLock { $0.trees[memo.path] = records }
        }
    }

    private static let processRecords = ProcessRecords()

    /// Hooks of the session are served by this process, so its records stay in memory instead of being written as
    /// files for other processes; a hook in another process (the fallback) hashes for itself. Seeds them with the
    /// records this process holds under `seed`, such as the persistent toolchain records.
    static func serve(session: URL, seed: URL?) {
        processRecords.serve(
            session.appendingPathComponent("input-digests-v1"), seededFrom: seed?.appendingPathComponent("input-digests-v1")
        )
    }

    static func isServing(session: URL) -> Bool {
        processRecords.isServed(session.appendingPathComponent("input-digests-v1"))
    }

    static func stopServing(session: URL) {
        processRecords.stopServing(session.appendingPathComponent("input-digests-v1"))
    }

    private var inMemory: Bool { sharedDirectory.map(Self.processRecords.isServed) ?? false }

    private let identify: (URL) throws -> Identity
    private let hashFile: (URL) throws -> REAPI.Digest
    private let sharedDirectory: URL?
    /// Digests of large files that outlive the session, under the cache's `verified` records: a dependency's rlib is
    /// keyed by every compilation that links it, and on a warm build it is the same file as in the build before.
    private let persistentDirectory: URL?
    private var entries: [URL: (Identity, REAPI.Digest)] = [:]
    private var supportedSources: Set<REAPI.Digest> = []
    private var loadedTrees: Set<URL> = []

    init(
        sessionDirectory: URL? = nil,
        persistentDirectory: URL? = nil,
        identify: @escaping (URL) throws -> Identity = CargoInputHasher.identity,
        hashFile: @escaping (URL) throws -> REAPI.Digest = REAPI.digest(file:)
    ) {
        sharedDirectory = sessionDirectory?.appendingPathComponent("input-digests-v1")
        self.persistentDirectory = persistentDirectory?.appendingPathComponent("input-digests-v1")
        self.identify = identify
        self.hashFile = hashFile
    }

    func digest(_ file: URL, shared: Bool = false) throws -> REAPI.Digest {
        let clock = Self.fileClock()
        let before = try identify(file)
        if before.precise, let (identity, digest) = entries[file], identity == before { return digest }
        let memo = shared && before.precise ? sharedDirectory?
            .appendingPathComponent(REAPI.digest(Data(file.path.utf8)).hash, isDirectory: false) : nil
        if let memo, let entry = Self.processRecords.file(memo), entry.identity == before {
            let digest = REAPI.Digest.with { $0.hash = entry.hash; $0.sizeBytes = entry.size }
            entries[file] = (before, digest)
            return digest
        }
        // Cargo starts many compilers at once: without this lock, each one hashes a large shared input such as
        // `librustc_driver` before any of them has recorded its digest.
        #if os(Windows)
            var lock: CargoWindows.Lock?
            defer { withExtendedLifetime(lock) {} }
        #else
            var lock: Int32 = -1
            defer { if lock >= 0 { close(lock) } }
        #endif
        let inMemory = memo != nil && inMemory
        if let memo, Int(before.fields[2]).map({ $0 >= 1_000_000 }) == true, inMemory || (try? readEntry(memo)) == nil {
            try? FileManager.default.createDirectory(at: memo.deletingLastPathComponent(), withIntermediateDirectories: true)
            #if os(Windows)
                lock = CargoWindows.Lock(memo.path + ".lock")
                _ = lock?.acquire()
            #else
                lock = open(memo.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
                if lock >= 0 { _ = flock(lock, LOCK_EX) }
            #endif
        }
        if inMemory, let memo, let entry = Self.processRecords.file(memo), entry.identity == before {
            let digest = REAPI.Digest.with { $0.hash = entry.hash; $0.sizeBytes = entry.size }
            entries[file] = (before, digest)
            return digest
        }
        if !inMemory, let memo, let entry = try? readEntry(memo), entry.identity == before {
            let digest = REAPI.Digest.with { $0.hash = entry.hash; $0.sizeBytes = entry.size }
            if (try? REAPI.validate(digest)) != nil, try identify(file) == before {
                entries[file] = (before, digest)
                Self.processRecords.setFile(memo, entry)
                return digest
            }
        }
        let lasting = memo.flatMap { memo in
            Int(before.fields[2]).map { $0 >= 1_000_000 } == true
                ? persistentDirectory?.appendingPathComponent(memo.lastPathComponent) : nil
        }
        if let lasting, let memo, let entry = try? readEntry(lasting), entry.identity == before {
            let digest = REAPI.Digest.with { $0.hash = entry.hash; $0.sizeBytes = entry.size }
            if (try? REAPI.validate(digest)) != nil, try identify(file) == before {
                entries[file] = (before, digest)
                if !inMemory, let data = try? JSONEncoder().encode(entry) { try? CargoBlobStore.write(data, to: memo) }
                Self.processRecords.setFile(memo, entry)
                return digest
            }
        }
        let digest = try hashFile(file)
        guard try identify(file) == before else { throw CargoCacheInvocation.CacheError.unsupported }
        guard Self.settled(before, before: clock) else { return digest }
        entries[file] = (before, digest)
        let entry = Entry(identity: before, hash: digest.hash, size: digest.sizeBytes)
        if let memo {
            let data = try? JSONEncoder().encode(entry)
            if !inMemory, let data { try? CargoBlobStore.write(data, to: memo) }
            if let lasting, let data { try? CargoBlobStore.write(data, to: lasting) }
            Self.processRecords.setFile(memo, entry)
        }
        return digest
    }

    /// Records a digest computed elsewhere (a blob hashed as it was stored) for the file's current identity, so later
    /// sessions reuse it without hashing the file again.
    func remember(_ file: URL, digest: REAPI.Digest, when accepts: (Identity) -> Bool = { _ in true }) {
        guard let sharedDirectory, let identity = try? identify(file), identity.precise, accepts(identity) else { return }
        let entry = Entry(identity: identity, hash: digest.hash, size: digest.sizeBytes)
        let memo = sharedDirectory.appendingPathComponent(REAPI.digest(Data(file.path.utf8)).hash, isDirectory: false)
        if !inMemory, let data = try? JSONEncoder().encode(entry) { try? CargoBlobStore.write(data, to: memo) }
        Self.processRecords.setFile(memo, entry)
    }

    /// `remember` for files by path, such as the hundreds a unit restoration writes: the served check once for all of
    /// them, and no URL per file. Their identities come from `lstat`, as `identity(_:)` takes them.
    func remember(_ files: [(path: String, digest: REAPI.Digest)], when accepts: (Identity, REAPI.Digest) -> Bool) {
        guard let sharedDirectory else { return }
        let directory = sharedDirectory.path
        let inMemory = inMemory
        for (path, digest) in files {
            guard let value = Self.regularFile(path) else { continue }
            let identity = Self.identity(value)
            guard identity.precise, accepts(identity, digest) else { continue }
            let entry = Entry(identity: identity, hash: digest.hash, size: digest.sizeBytes)
            let memo = directory + "/" + REAPI.digest(Data(path.utf8)).hash
            if !inMemory, let data = try? JSONEncoder().encode(entry) {
                try? CargoBlobStore.write(data, to: URL(fileURLWithPath: memo, isDirectory: false))
            }
            Self.processRecords.setFile(memo, entry)
        }
    }

    private func readEntry(_ file: URL) throws -> Entry {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        return try JSONDecoder().decode(Entry.self, from: handle.read(upToCount: 4096) ?? Data())
    }

    /// Batch the session memo reads, never directory discovery or per-file identity checks.
    func withSharedDigests<T>(under root: URL, body: () throws -> T) throws -> T {
        guard let sharedDirectory, loadedTrees.insert(root).inserted else { return try body() }
        let memo = sharedDirectory.appendingPathComponent("tree-" + REAPI.digest(Data(root.path.utf8)).hash)
        let prefix = root.path + "/"
        // Already read or written by this process: the records seed identity checks, and the file is rewritten only
        // when they change.
        if let known = Self.processRecords.tree(memo) {
            load(known, prefix: prefix)
            let result = try body()
            let records = records(prefix: prefix)
            if records != known { save(records, to: memo) }
            return result
        }
        if inMemory {
            let result = try body()
            save(records(prefix: prefix), to: memo)
            return result
        }
        // Cargo starts many compilers at once. Without this lock each one hashes the whole toolchain
        // before any of them publishes the memo; with it, one hashes and the rest reuse its records.
        try? FileManager.default.createDirectory(at: sharedDirectory, withIntermediateDirectories: true)
        #if os(Windows)
            let lock = CargoWindows.Lock(memo.path + ".lock")
            _ = lock?.acquire()
            defer { withExtendedLifetime(lock) {} }
        #else
            let lock = open(memo.path + ".lock", O_CREAT | O_RDWR | O_CLOEXEC, 0o600)
            if lock >= 0 { _ = flock(lock, LOCK_EX) }
            defer { if lock >= 0 { close(lock) } }
        #endif
        var previous: [String: Entry] = [:]
        if let handle = try? FileHandle(forReadingFrom: memo) {
            defer { try? handle.close() }
            if let data = try? handle.read(upToCount: 2_000_001), data.count <= 2_000_000,
               let records = try? JSONDecoder().decode([String: Entry].self, from: data), records.count <= 10000
            {
                previous = records
                load(records, prefix: prefix)
            }
        }
        let result = try body()
        let records = records(prefix: prefix)
        if records != previous { save(records, to: memo) } else { Self.processRecords.setTree(memo, records) }
        return result
    }

    private func load(_ records: [String: Entry], prefix: String) {
        for (path, record) in records where path.hasPrefix(prefix) {
            let digest = REAPI.Digest.with { $0.hash = record.hash; $0.sizeBytes = record.size }
            let file = URL(fileURLWithPath: path, isDirectory: false)
            if (try? REAPI.validate(digest)) != nil, entries[file] == nil {
                entries[file] = (record.identity, digest)
            }
        }
    }

    private func records(prefix: String) -> [String: Entry] {
        entries.reduce(into: [String: Entry]()) { records, entry in
            if entry.key.path.hasPrefix(prefix) {
                records[entry.key.path] = Entry(identity: entry.value.0, hash: entry.value.1.hash, size: entry.value.1.sizeBytes)
            }
        }
    }

    private func save(_ records: [String: Entry], to memo: URL) {
        guard records.count <= 10000 else { return }
        if !inMemory {
            guard let data = try? JSONEncoder().encode(records), data.count <= 2_000_000 else { return }
            try? CargoBlobStore.write(data, to: memo)
        }
        Self.processRecords.setTree(memo, records)
    }

    /// Admission is attached to the exact bytes in the key, not a second, independently read version of the source.
    func sourceDigest(_ file: URL, validate: (Data) throws -> Void) throws -> REAPI.Digest {
        let clock = Self.fileClock()
        let before = try identify(file)
        if before.precise, let (identity, digest) = entries[file], identity == before, supportedSources.contains(digest) {
            return digest
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        let data = try handle.read(upToCount: 2_000_001) ?? Data()
        guard data.count <= 2_000_000, try handle.seekToEnd() == UInt64(data.count), try identify(file) == before else {
            throw CargoCacheInvocation.CacheError.unsupported
        }
        let digest = REAPI.digest(data)
        if !supportedSources.contains(digest) {
            try validate(data)
            supportedSources.insert(digest)
        }
        if Self.settled(before, before: clock) { entries[file] = (before, digest) }
        return digest
    }

    static func regularFile(_ path: String) -> CargoFileStatus? {
        #if os(Windows)
            guard let value = CargoFileStatus(path), !value.directory else { return nil }
        #else
            var value = stat()
            guard lstat(path, &value) == 0, value.st_mode & mode_t(S_IFMT) == mode_t(S_IFREG) else { return nil }
        #endif
        return value
    }

    static func identity(_ file: URL) throws -> Identity {
        guard let value = regularFile(file.path) else {
            throw CargoCacheInvocation.CacheError.unsupported
        }
        return identity(value)
    }

    // The clock file times are taken from. Linux stamps files from its coarse real-time clock, which advances once per
    // tick (4 ms on common kernels), not from the clock's full resolution.
    #if os(Windows)
        typealias FileTime = CargoFileStatus.Time
        static func fileClock() -> FileTime { .now() }
    #else
        typealias FileTime = timespec
        static func fileClock() -> FileTime {
            var now = timespec()
            #if os(Linux)
                clock_gettime(CLOCK_REALTIME_COARSE, &now)
            #else
                clock_gettime(CLOCK_REALTIME, &now)
            #endif
            return now
        }
    #endif

    /// Whether `identity` may stand for what was read from the file: it is precise and the file last changed before
    /// `clock`, read before its contents were. A later write then gets a later change time; a same-size rewrite within
    /// the tick the file last changed in leaves every field as it was, so such a read is used once and not remembered,
    /// as git treats racily clean files. Records of files Tuist wrote itself (`remember`) don't need this.
    static func settled(_ identity: Identity, before clock: FileTime) -> Bool {
        guard identity.precise, identity.fields.count == 8, let seconds = Int(identity.fields[6], radix: 10),
              let nanoseconds = Int(identity.fields[7], radix: 10)
        else { return false }
        return (seconds, nanoseconds) < (Int(clock.tv_sec), Int(clock.tv_nsec))
    }

    /// The identity of a regular file whose status the caller already has, such as from a directory walk.
    static func identity(_ value: CargoFileStatus) -> Identity {
        #if os(Linux)
            let modified = value.st_mtim
            let changed = value.st_ctim
        #else
            let modified = value.st_mtimespec
            let changed = value.st_ctimespec
        #endif
        return Identity(
            fields: [
                String(value.st_dev), String(value.st_ino), String(value.st_size), String(value.st_mode),
                String(modified.tv_sec), String(modified.tv_nsec), String(changed.tv_sec), String(changed.tv_nsec),
            ],
            precise: changed.tv_nsec != 0
        )
    }
}
