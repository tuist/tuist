import Crypto
import Foundation
#if canImport(Darwin)
    import Darwin
#endif

/// Tells apart the coverage of the tests a libtest binary runs one after another in one process (`--test-threads=1`),
/// as TestCoverageAttribution does for XCTest, so code coverage doesn't start a process per test. A small library
/// injected with `DYLD_INSERT_LIBRARIES` on macOS and `LD_PRELOAD` on Linux watches what libtest writes to standard
/// output: it copies the binary's coverage counters when libtest prints `test <name> ... ` and compares them when it
/// prints the result, and appends one line per test to the file `TUIST_CARGO_TEST_RECORD` names:
/// `<sequence>\t<nanoseconds>\t<result>\t<name>\t<counter>:<delta>,...`. The processes a test starts, such as the
/// package's executable in an integration test, write their profiles as `<TUIST_CARGO_TEST_PROFILES>-<sequence>-…`.
enum CargoTestRecorder { // swiftlint:disable:this type_body_length
    /// The built library, which coverage's preparation hands the scheduler.
    static let libraryVariable = "TUIST_CARGO_TEST_RECORDER"
    static let recordVariable = "TUIST_CARGO_TEST_RECORD"
    static let profilesVariable = "TUIST_CARGO_TEST_PROFILES"
    static let recordExtension = "tests"

    #if os(macOS)
        static let compilerArguments = ["-dynamiclib", "-O2", "-arch", "arm64", "-arch", "arm64e"]
        static let linkArguments: [String] = []
        static let libraryExtension = "dylib"
        static let loaderVariable = "DYLD_INSERT_LIBRARIES"
    #else
        static let compilerArguments = ["-shared", "-fPIC", "-O2"]
        static let linkArguments = ["-ldl"]
        static let libraryExtension = "so"
        static let loaderVariable = "LD_PRELOAD"
    #endif

    /// One test of a recorded binary.
    struct Test: Equatable {
        var sequence: Int
        var nanoseconds: UInt64
        /// libtest's result word, such as `ok` or `FAILED`.
        var result: String
        var name: String
        /// The counters of the binary that moved while it ran, by index, and by how much.
        var counters: [(index: Int, delta: UInt64)]

        static func == (lhs: Self, rhs: Self) -> Bool {
            lhs.sequence == rhs.sequence && lhs.nanoseconds == rhs.nanoseconds && lhs.result == rhs.result
                && lhs.name == rhs.name && lhs.counters.map(\.index) == rhs.counters.map(\.index)
                && lhs.counters.map(\.delta) == rhs.counters.map(\.delta)
        }
    }

    /// The tests a record holds, in the order they ran; a line a killed process left unfinished is left out.
    static func parse(_ data: Data) -> [Test] {
        String(decoding: data, as: UTF8.self).split(separator: "\n", omittingEmptySubsequences: true).compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false)
            guard fields.count == 5, let sequence = Int(fields[0]), let nanoseconds = UInt64(fields[1]) else { return nil }
            var counters: [(index: Int, delta: UInt64)] = []
            for pair in fields[4].split(separator: ",") {
                let parts = pair.split(separator: ":")
                guard parts.count == 2, let index = Int(parts[0]), let delta = UInt64(parts[1]) else { return nil }
                counters.append((index, delta))
            }
            let result = fields[2].replacingOccurrences(of: "\u{1B}\\[[0-9;]*m", with: "", options: .regularExpression)
            return Test(
                sequence: sequence, nanoseconds: nanoseconds, result: result, name: String(fields[3]), counters: counters
            )
        }
    }

    /// The environment a recorded binary starts with: the recorder loaded before whatever the caller preloads.
    static func environment(_ environment: [String: String], library: String, record: String) -> [String: String] {
        var result = environment
        result[loaderVariable] = ([library] + [environment[loaderVariable]].compactMap { $0 }.filter { !$0.isEmpty })
            .joined(separator: ":")
        result[recordVariable] = "\(record).\(recordExtension)"
        result[profilesVariable] = record
        result["LLVM_PROFILE_FILE"] = "\(record)-%p-%m.profraw"
        return result
    }

    /// Builds the recorder once per cache directory with the system C compiler (`xcrun clang` on macOS, `cc` from
    /// `PATH` on Linux), and checks that it loads. `nil` when unsupported or unavailable: tests then run a process each.
    static func prepare(cacheDirectory: URL, environment: [String: String] = ProcessInfo.processInfo.environment) -> URL? {
        #if (os(macOS) && arch(arm64)) || (os(Linux) && (arch(x86_64) || arch(arm64)))
            #if os(macOS)
                let compiler = ["/usr/bin/xcrun", "clang"]
                let platform = ""
            #else
                guard let cc = (environment["PATH"] ?? "/usr/bin:/bin").split(separator: ":")
                    .map({ String($0) + "/cc" })
                    .first(where: { $0.hasPrefix("/") && FileManager.default.isExecutableFile(atPath: $0) })
                else { return nil }
                let compiler = [cc]
                #if arch(x86_64)
                    let platform = "x86_64 \(cc)"
                #else
                    let platform = "arm64 \(cc)"
                #endif
            #endif
            let identity = SHA256.hash(
                data: Data((platform + (compilerArguments + linkArguments).joined(separator: " ") + source).utf8)
            ).map { String(format: "%02x", $0) }.joined()
            let directory = cacheDirectory.appendingPathComponent("test-recorder")
            let library = directory.appendingPathComponent("\(identity.prefix(16)).\(libraryExtension)")
            if FileManager.default.isReadableFile(atPath: library.path) { return library }
            do {
                try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
                let staging = directory.appendingPathComponent(UUID().uuidString)
                try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: true)
                defer { try? FileManager.default.removeItem(at: staging) }
                let file = staging.appendingPathComponent("recorder.c")
                try Data(source.utf8).write(to: file)
                let output = staging.appendingPathComponent("recorder.\(libraryExtension)")
                guard run(
                    compiler[0], Array(compiler.dropFirst()) + compilerArguments + ["-o", output.path, file.path] + linkArguments,
                    environment: nil
                ) else { return nil }
                // A library the loader can't load only makes it warn, on the test's standard error.
                let errors = staging.appendingPathComponent("check.err")
                guard run(
                    "/bin/sh", ["-c", ":"], environment: ["PATH": "/usr/bin:/bin", loaderVariable: output.path],
                    errors: errors
                ), (try? Data(contentsOf: errors))?.isEmpty == true else { return nil }
                // Another run may have built it meanwhile; either copy is the same.
                if !FileManager.default.fileExists(atPath: library.path) {
                    try? FileManager.default.moveItem(at: output, to: library)
                }
                return FileManager.default.isReadableFile(atPath: library.path) ? library : nil
            } catch { return nil }
        #else
            return nil
        #endif
    }

    /// Whether the loader can inject the recorder into the test binary at `path`: a dynamically linked ELF executable
    /// of this machine's architecture on Linux (a static one, such as a musl target's, ignores `LD_PRELOAD`), an
    /// executable with an arm64 slice on macOS (an x86_64 one runs under Rosetta). Otherwise its tests run a process
    /// each, since a batch the recorder can't watch only runs them twice.
    static func loads(into path: String) -> Bool {
        guard let handle = FileHandle(forReadingAtPath: path) else { return false }
        defer { try? handle.close() }
        let header = (try? handle.read(upToCount: 4096)) ?? Data()
        func load<T: FixedWidthInteger>(_ offset: Int, _: T.Type) -> T? {
            guard offset + MemoryLayout<T>.size <= header.count else { return nil }
            return header[header.startIndex + offset ..< header.startIndex + offset + MemoryLayout<T>.size]
                .enumerated().reduce(T(0)) { $0 | T($1.element) << (8 * $1.offset) }
        }
        #if os(Linux)
            #if arch(x86_64)
                let machine: UInt16 = 62
            #else
                let machine: UInt16 = 183
            #endif
            guard header.prefix(4).elementsEqual([0x7F, 0x45, 0x4C, 0x46]), header.count >= 64,
                  header[header.startIndex + 4] == 2, header[header.startIndex + 5] == 1,
                  load(0x12, UInt16.self) == machine,
                  let headers = load(0x20, UInt64.self), let size = load(0x36, UInt16.self),
                  let count = load(0x38, UInt16.self)
            else { return false }
            // PT_INTERP: the program names the loader that reads `LD_PRELOAD`.
            return (0 ..< Int(count)).contains { index in
                load(Int(headers) + index * Int(size), UInt32.self) == 3
            }
        #else
            let arm64: UInt32 = 0x0100_000C
            switch load(0, UInt32.self) {
            case 0xFEED_FACF?:
                return load(4, UInt32.self) == arm64
            case 0xBEBA_FECA?, 0xBFBA_FECA?:
                // Universal header, big endian: `nfat_arch`, then 20-byte (32-bit) or 32-byte (64-bit) entries.
                let wide = load(0, UInt32.self) == 0xBFBA_FECA
                guard let count = load(4, UInt32.self).map(\.byteSwapped) else { return false }
                return (0 ..< Int(min(count, 64))).contains { index in
                    load(8 + index * (wide ? 32 : 20), UInt32.self)?.byteSwapped == arm64
                }
            default:
                return false
            }
        #endif
    }

    private static func run(
        _ executable: String, _ arguments: [String], environment: [String: String]?, errors: URL? = nil
    ) -> Bool {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let environment { process.environment = environment }
        process.standardOutput = FileHandle.nullDevice
        if let errors, FileManager.default.createFile(atPath: errors.path, contents: nil),
           let handle = try? FileHandle(forWritingTo: errors)
        {
            process.standardError = handle
        } else {
            process.standardError = FileHandle.nullDevice
        }
        do {
            try process.run()
            process.waitUntilExit()
        } catch { return false }
        return process.terminationStatus == 0
    }

    static let source = #"""
    #if defined(__linux__)
    #define _GNU_SOURCE
    #endif
    #include <dlfcn.h>
    #include <fcntl.h>
    #include <stdint.h>
    #include <stdio.h>
    #include <stdlib.h>
    #include <string.h>
    #include <time.h>
    #include <unistd.h>
    #if defined(__APPLE__)
    #include <mach-o/dyld.h>
    #include <mach-o/getsect.h>
    #define INTERPOSE(replacement, replacee) \
        __attribute__((used)) static struct { const void *a; const void *b; } interpose_##replacee \
        __attribute__((section("__DATA,__interpose"))) = { (const void *)&replacement, (const void *)&replacee };
    #else
    #include <elf.h>
    #include <link.h>
    #endif

    /* Between libtest's `test <name> ... ` and the result it prints after it, only that test runs (`--test-threads=1`),
       so the counters that moved in between are its own. */

    static int record = -1;
    static char *profiles;
    static uint64_t *counters;
    static size_t count;
    static uint64_t *before;
    static char *current;
    static uint64_t started;
    static unsigned sequence;
    static unsigned current_sequence;

    #if defined(__APPLE__)
    #define real_write write
    #else
    static ssize_t (*real_write)(int, const void *, size_t);
    #endif

    static uint64_t now(void) {
        struct timespec time;
        clock_gettime(CLOCK_MONOTONIC, &time);
        return (uint64_t)time.tv_sec * 1000000000ull + (uint64_t)time.tv_nsec;
    }

    #if !defined(__APPLE__)
    static uintptr_t bias;
    static int first_object(struct dl_phdr_info *info, size_t size, void *data) {
        (void)size; (void)data;
        bias = info->dlpi_addr;
        return 1;
    }

    /* The program's counters section, found by its section header: the loader maps no section names. */
    static void locate(void) {
        int file = open("/proc/self/exe", O_RDONLY | O_CLOEXEC);
        if (file < 0) return;
        Elf64_Ehdr header;
        if (pread(file, &header, sizeof header, 0) == sizeof header && header.e_shentsize == sizeof(Elf64_Shdr)
            && header.e_shstrndx < header.e_shnum) {
            size_t length = (size_t)header.e_shnum * sizeof(Elf64_Shdr);
            Elf64_Shdr *sections = malloc(length);
            if (sections && pread(file, sections, length, (off_t)header.e_shoff) == (ssize_t)length) {
                Elf64_Shdr names = sections[header.e_shstrndx];
                char *table = malloc(names.sh_size + 1);
                if (table && pread(file, table, names.sh_size, (off_t)names.sh_offset) == (ssize_t)names.sh_size) {
                    table[names.sh_size] = 0;
                    for (int index = 0; index < header.e_shnum; index++) {
                        if (sections[index].sh_name < names.sh_size
                            && strcmp(table + sections[index].sh_name, "__llvm_prf_cnts") == 0) {
                            dl_iterate_phdr(first_object, NULL);
                            counters = (uint64_t *)(bias + sections[index].sh_addr);
                            count = sections[index].sh_size / 8;
                        }
                    }
                }
                free(table);
            }
            free(sections);
        }
        close(file);
    }
    #else
    /* The program's counters section. While an inserted library's constructor runs, dyld can list that library first,
       so the program is the image that is an executable rather than image 0. */
    static void locate(void) {
        for (uint32_t index = 0; index < _dyld_image_count(); index++) {
            const struct mach_header_64 *header = (const struct mach_header_64 *)_dyld_get_image_header(index);
            if (!header || header->filetype != MH_EXECUTE) continue;
            unsigned long size = 0;
            uint8_t *data = getsectiondata(header, "__DATA", "__llvm_prf_cnts", &size);
            if (data) {
                counters = (uint64_t *)data;
                count = size / 8;
            }
            return;
        }
    }
    #endif

    __attribute__((constructor)) static void start(void) {
    #if !defined(__APPLE__)
        real_write = (ssize_t (*)(int, const void *, size_t))dlsym(RTLD_NEXT, "write");
    #endif
        const char *path = getenv("TUIST_CARGO_TEST_RECORD");
        const char *directory = getenv("TUIST_CARGO_TEST_PROFILES");
        if (path && *path) {
            locate();
            if (count) before = malloc(count * 8);
            /* Without the counters it writes no record, so the scheduler runs these tests a process each instead. */
            if (before) record = open(path, O_WRONLY | O_CREAT | O_APPEND | O_CLOEXEC, 0600);
            if (record >= 0 && directory && *directory) profiles = strdup(directory);
        }
        /* The processes the tests start record nothing. */
        unsetenv("TUIST_CARGO_TEST_RECORD");
        unsetenv("TUIST_CARGO_TEST_PROFILES");
    }

    static void finish(const char *result, size_t length) {
        uint64_t elapsed = now() - started;
        size_t moved = 0;
        for (size_t index = 0; index < count; index++) moved += counters[index] != before[index];
        size_t capacity = 256 + strlen(current) + length + moved * 42;
        char *line = malloc(capacity);
        if (line) {
            int used = snprintf(line, capacity, "%u\t%llu\t%.*s\t%s\t", current_sequence,
                (unsigned long long)elapsed, (int)length, result, current);
            size_t offset = used > 0 ? (size_t)used : 0;
            for (size_t index = 0; index < count && offset + 42 < capacity; index++) {
                if (counters[index] == before[index]) continue;
                used = snprintf(line + offset, capacity - offset, "%zu:%llu,", index,
                    (unsigned long long)(counters[index] - before[index]));
                if (used > 0) offset += (size_t)used;
            }
            line[offset++] = '\n';
            real_write(record, line, offset);
            free(line);
        }
        free(current);
        current = NULL;
    }

    /* libtest's result word, past any color: what ends a test, unlike output its processes write in between. */
    static int is_result(const char *text, size_t length) {
        size_t start = 0;
        while (start + 1 < length && text[start] == 0x1b && text[start + 1] == '[') {
            start += 2;
            while (start < length && text[start] != 'm') start++;
            start++;
        }
        const char *words[] = { "ok", "FAILED", "ignored" };
        for (size_t index = 0; index < 3; index++) {
            size_t word = strlen(words[index]);
            if (start + word <= length && memcmp(text + start, words[index], word) == 0) return 1;
        }
        return 0;
    }

    static void observe(const char *text, size_t length) {
        if (length > 9 && memcmp(text, "test ", 5) == 0 && memcmp(text + length - 5, " ... ", 5) == 0
            && !memchr(text, '\n', length)) {
            if (current) finish("?", 1);
            current = strndup(text + 5, length - 10);
            current_sequence = sequence++;
            if (profiles) {
                char pattern[4096];
                snprintf(pattern, sizeof pattern, "%s-%u-%%p-%%m.profraw", profiles, current_sequence);
                setenv("LLVM_PROFILE_FILE", pattern, 1);
            }
            if (count) memcpy(before, counters, count * 8);
            started = now();
        } else if (current && is_result(text, length)) {
            size_t word = 0;
            while (word < length && text[word] != '\n') word++;
            finish(text, word);
        }
    }

    ssize_t tuist_write(int descriptor, const void *buffer, size_t length) {
        if (descriptor == 1 && record >= 0 && buffer) observe(buffer, length);
        return real_write(descriptor, buffer, length);
    }

    #if defined(__APPLE__)
    INTERPOSE(tuist_write, write)
    #else
    ssize_t write(int descriptor, const void *buffer, size_t length) { return tuist_write(descriptor, buffer, length); }
    #endif
    """#
}
