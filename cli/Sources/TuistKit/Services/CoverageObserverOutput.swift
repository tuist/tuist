import Foundation
import TuistCoverageMapping

/// What TestCoverageAttribution (https://github.com/tuist/TestCoverageAttribution) wrote for one test
/// process: the instrumented images with the sections that name their functions, and one record
/// per scope with the coverage counters that moved in it.
struct CoverageObserverOutput {
    enum RecordKind: UInt8 {
        case gap = 0
        case xctest = 1
        case swiftTesting = 2
    }

    struct Record: Equatable {
        var kind: RecordKind
        var overlapped: Bool
        var module: String
        var suite: String
        var name: String
        /// Counter indices per image index.
        var counters: [Int: [UInt32]]
        /// How much each of `counters` moved, in the same order.
        var deltas: [Int: [UInt64]] = [:]
    }

    struct Image {
        var path: String
        /// The function each counter belongs to, by counter index; nil where no record claims it.
        var functionByCounter: [String?]
        /// The counters each function owns, ascending by first counter.
        var functions: [ProfileData.FunctionCounters] = []
    }

    /// A process a UI test launched, and the scope that launched it: a test, or a suite with an
    /// empty name when it was launched outside a test (a class `setUp`).
    struct Launch: Equatable {
        struct Scope: Hashable {
            var module: String
            var suite: String
            var name: String
        }

        var processIdentifier: Int32
        var scope: Scope
    }

    var images: [Int: Image]
    var records: [Record]

    init(images: [Int: Image], records: [Record]) {
        self.images = images
        self.records = records
    }

    init(directory: URL) throws {
        var images: [Int: Image] = [:]
        let table = try String(contentsOf: directory.appendingPathComponent("images.tsv"), encoding: .utf8)
        for line in table.split(separator: "\n") {
            let fields = line.split(separator: "\t", maxSplits: 4, omittingEmptySubsequences: false)
            guard fields.count == 5,
                  let index = Int(fields[0]),
                  let countersSize = Int(fields[1]),
                  let dataAddress = UInt64(fields[2]),
                  let countersAddress = UInt64(fields[3])
            else { continue }
            let data = try Data(contentsOf: directory.appendingPathComponent("\(index).data"))
            let names = (try? Data(contentsOf: directory.appendingPathComponent("\(index).names"))) ?? Data()
            let functions = ProfileData.functionCounters(
                data: data, dataAddress: dataAddress, countersAddress: countersAddress, countersSize: countersSize
            )
            images[index] = Image(
                path: String(fields[4]),
                functionByCounter: ProfileData.functionByCounter(
                    functions: functions, names: ProfileData.parseNames(names), countersSize: countersSize
                ),
                functions: functions.sorted { $0.first < $1.first }
            )
        }
        self.images = images
        records = Self.parseRecords(try Data(contentsOf: directory.appendingPathComponent("records.bin")))
    }

    /// The functions a record's counters belong to, per image path.
    func functions(of record: Record) -> [String: Set<String>] {
        var result: [String: Set<String>] = [:]
        for (imageIndex, counters) in record.counters {
            guard let image = images[imageIndex] else { continue }
            for counter in counters {
                let index = Int(counter)
                guard index < image.functionByCounter.count, let function = image.functionByCounter[index] else { continue }
                result[image.path, default: []].insert(function)
            }
        }
        return result
    }

    // MARK: - Launches

    /// See `record_launch()` in TestCoverageAttribution's observer: one `pid\tmodule\tsuite\tname`
    /// line per launch, written apart from the records, so a process whose recording stopped still
    /// says what it launched. A line cut off mid-write is dropped.
    static func launches(directory: URL) -> [Launch] {
        guard let text = try? String(contentsOf: directory.appendingPathComponent("launches.tsv"), encoding: .utf8)
        else { return [] }
        return parseLaunches(text)
    }

    static func parseLaunches(_ text: String) -> [Launch] {
        var lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        lines.removeLast()
        return lines.compactMap { line in
            let fields = line.split(separator: "\t", maxSplits: 3, omittingEmptySubsequences: false)
            guard fields.count == 4, let pid = Int32(fields[0]), pid > 0, !fields[1].isEmpty else { return nil }
            return Launch(
                processIdentifier: pid,
                scope: Launch.Scope(module: String(fields[1]), suite: String(fields[2]), name: String(fields[3]))
            )
        }
    }

    // MARK: - Records

    static let recordVersion: UInt8 = 1

    /// See `write_record()` in TestCoverageAttribution's observer. A truncated tail (a process
    /// killed mid-write) or a record of a version other than ``recordVersion`` ends the list at
    /// the last whole record.
    static func parseRecords(_ data: Data) -> [Record] {
        var reader = ByteReader(data)
        var records: [Record] = []
        while !reader.isAtEnd {
            guard let kindByte = reader.u8(), let flags = reader.u8(), reader.u8() == Self.recordVersion, reader.u8() != nil,
                  let module = reader.string(), let suite = reader.string(), let name = reader.string(),
                  let imageCount = reader.u32()
            else { break }
            var counters: [Int: [UInt32]] = [:]
            var deltas: [Int: [UInt64]] = [:]
            var complete = true
            for _ in 0 ..< imageCount {
                guard let index = reader.u32(), let count = reader.u32(), let indices = reader.u32Array(Int(count)),
                      let moved = reader.u64Array(Int(count))
                else {
                    complete = false
                    break
                }
                counters[Int(index)] = indices
                deltas[Int(index)] = moved
            }
            guard complete, let kind = RecordKind(rawValue: kindByte) else { break }
            records.append(Record(
                kind: kind, overlapped: flags & 1 == 1, module: module, suite: suite, name: name, counters: counters,
                deltas: deltas
            ))
        }
        return records
    }
}
