import Foundation
import TuistCoverageMapping

extension CargoCoverage {
    /// A test's `test` scope: the tests of `module` it ran, by name.
    struct Unit: Hashable {
        let module: String
        let test: String?
    }

    /// An instrumented image a batch's coverage is decoded with: its coverage mapping, checked against `llvm-cov`'s
    /// report of the run's profiles of it, and what owns each of its counters.
    private struct Image {
        let path: String
        let profiling: ObjectFile.Profiling
        var verified: VerifiedCoverageMapping
        /// The regions of each trusted file, sorted once for every test it decodes.
        var ordered: [Int: [(function: Int, region: CoverageMapping.Region)]] = [:]
        /// The index into `profiling.functions` of the function each counter belongs to, -1 for none.
        let owners: [Int]

        init?(path: String) {
            guard let data = try? Data(contentsOf: URL(fileURLWithPath: path), options: .mappedIfSafe),
                  let profiling = ObjectFile.profiling(of: data), !profiling.functions.isEmpty,
                  let mapping = CoverageMapping(imagePath: path)
            else { return nil }
            self.path = path
            self.profiling = profiling
            verified = VerifiedCoverageMapping(mapping: mapping, verifiedFiles: [])
            var owners = Array(repeating: -1, count: profiling.counters)
            for (index, function) in profiling.functions.enumerated() {
                for counter in function.first ..< function.first + function.count {
                    owners[counter] = index
                }
            }
            self.owners = owners
        }

        /// Trusts the files whose lines, decoded from `totals`, the counters of every profile `report` read, are those
        /// `report` gives.
        mutating func verify(totals: [UInt64], report: [String: LCOVFile]) {
            var counts: [CoverageMapping.FunctionKey: [UInt64]] = [:]
            // A function with more than one record, as `llvm-profdata` merges them: their counts add up.
            for function in profiling.functions {
                let values = totals[function.first ..< function.first + function.count]
                counts[
                    .init(reference: function.reference, hash: function.hash),
                    default: Array(repeating: 0, count: values.count)
                ]
                    = zip(
                        counts[.init(reference: function.reference, hash: function.hash)] ?? Array(
                            repeating: 0,
                            count: values.count
                        ),
                        values
                    )
                    .map { $0 &+ $1 }
            }
            verified = VerifiedCoverageMapping(
                mapping: verified.mapping,
                executableLines: report.mapValues { IndexSet(integers: $0.lines.keys) },
                coveredLines: report.mapValues { IndexSet(integers: $0.lines.filter { $0.value > 0 }.keys) },
                profileCounts: counts
            )
            ordered = Dictionary(uniqueKeysWithValues: verified.verifiedFiles
                .map { ($0, verified.mapping.orderedRegions(file: $0)) })
        }

        /// The lines counters that moved by `deltas` ran, per source file; a file the mapping isn't trusted for has
        /// none, only its path.
        func lines(_ deltas: [(index: Int, delta: UInt64)], into result: inout [String: Set<Int>]) {
            let mapping = verified.mapping
            var counts: [Int: [UInt64]] = [:]
            var files: Set<Int> = []
            for (counter, delta) in deltas where delta > 0 && counter < owners.count && owners[counter] >= 0 {
                let owner = profiling.functions[owners[counter]]
                guard let function = mapping.functionIndex[.init(reference: owner.reference, hash: owner.hash)] else {
                    continue
                }
                if counts[function] == nil {
                    counts[function] = Array(repeating: 0, count: owner.count)
                    files.formUnion(mapping.functions[function].regions.map(\.file))
                }
                counts[function]?[counter - owner.first] &+= delta
            }
            for file in files {
                let path = mapping.files[file]
                guard let regions = ordered[file] else {
                    if result[path] == nil { result[path] = [] }
                    continue
                }
                let covered = mapping.lines(ordered: regions, counts: counts).filter { $0.value > 0 }.keys
                guard !covered.isEmpty else { continue }
                result[path, default: []].formUnion(covered)
            }
        }
    }

    /// The `test` scopes of the tests the test recorder watched run one after another in a process (`CargoTestRecorder`):
    /// the counters of the test binary that moved while each ran, and the profiles of the processes it started, decoded
    /// with each image's coverage mapping as Xcode's evidence is (`VerifiedCoverageMapping`). `llvm-cov` reads each image
    /// once, over all of the run's profiles of it, to check the decoding, instead of once per test.
    func batchReports(
        _ batches: [Process], executables: [String], work: URL
    ) async -> (reports: [Unit: [String: [Int]]], failed: Bool) {
        guard !batches.isEmpty else { return ([:], false) }
        var images: [String: Image] = [:]
        var failed = false
        // A batch's own profiles are `<record>-<pid>-<module>.profraw`; those of a process its test `<sequence>` started,
        // `<record>-<sequence>-<pid>-<module>.profraw`.
        func sequence(_ profile: URL) -> Int? {
            let parts = profile.deletingPathExtension().lastPathComponent.split(separator: "-")
            return parts.count == 4 ? Int(parts[1]) : nil
        }
        let candidates = Array(Set(batches.map(\.binary) + executables)).sorted()
        func image(_ path: String) -> Image? {
            if let image = images[path] { return image }
            guard let image = Image(path: path) else { return nil }
            images[path] = image
            return image
        }
        // Every profile, by the image that wrote it, with its counters.
        var written: [String: [(profile: URL, counters: [UInt64])]] = [:]
        var children: [URL: (image: String, counters: [UInt64])] = [:]
        for batch in batches {
            for profile in batch.profiles {
                guard let data = try? Data(contentsOf: profile) else { continue }
                let own = sequence(profile) == nil
                let paths = own ? [batch.binary] : [batch.binary] + candidates.filter { $0 != batch.binary }
                for path in paths {
                    guard let image = image(path),
                          let counters = ProfileData.counters(rawProfile: data, object: image.profiling)
                    else { continue }
                    written[path, default: []].append((profile, counters))
                    if !own { children[profile] = (path, counters) }
                    break
                }
            }
        }
        for (index, path) in written.keys.sorted().enumerated() {
            guard var image = images[path], let profiles = written[path] else { continue }
            var totals = Array(repeating: UInt64(0), count: image.profiling.counters)
            for profile in profiles {
                for (counter, value) in profile.counters.enumerated() {
                    totals[counter] &+= value
                }
            }
            guard let report = await export(
                profiles: profiles.map(\.profile), objects: [path], functions: false, name: "image-\(index)", work: work
            ) else {
                failed = true
                continue
            }
            image.verify(totals: totals, report: report)
            images[path] = image
        }

        // Every test, with what its binary's counters and its processes' profiles moved; decoded on every core.
        struct Work {
            let unit: Unit
            let binary: String
            let counters: [(index: Int, delta: UInt64)]
            let started: [(image: String, counters: [UInt64])]
        }
        var work: [Work] = []
        for batch in batches {
            guard images[batch.binary] != nil, let tests = batch.tests, let data = try? Data(contentsOf: tests) else {
                failed = true
                continue
            }
            var started: [Int: [(image: String, counters: [UInt64])]] = [:]
            for profile in batch.profiles {
                if let number = sequence(profile), let child = children[profile] { started[number, default: []].append(child) }
            }
            for test in CargoTestRecorder.parse(data) where test.result != "?" {
                let name = test.name.components(separatedBy: " - ").first ?? test.name
                work.append(Work(
                    unit: Unit(module: batch.module, test: name), binary: batch.binary,
                    counters: test.counters, started: started[test.sequence] ?? []
                ))
            }
        }
        let decoded = images
        var results = Array(repeating: [String: Set<Int>](), count: work.count)
        let lock = NSLock()
        DispatchQueue.concurrentPerform(iterations: work.count) { index in
            let item = work[index]
            var lines: [String: Set<Int>] = [:]
            decoded[item.binary]?.lines(item.counters, into: &lines)
            for child in item.started {
                decoded[child.image]?.lines(
                    child.counters.enumerated().filter { $0.element > 0 }.map { ($0.offset, $0.element) }, into: &lines
                )
            }
            lock.lock()
            results[index] = lines
            lock.unlock()
        }
        var reports: [Unit: [String: Set<Int>]] = [:]
        for (item, lines) in zip(work, results) {
            // A test that ran in more than one batch, as when it was retried, gets the union of its attempts.
            reports[item.unit] = (reports[item.unit] ?? [:]).merging(lines) { $0.union($1) }
        }
        return (reports.mapValues { $0.mapValues { $0.sorted() } }, failed)
    }
}
