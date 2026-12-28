import Foundation
import TuistCoverageMapping

extension VerifiedCoverageMapping {
    init(
        mapping: CoverageMapping,
        report: TestCoverageEvidenceService.LCOVFunctionTable,
        profileCounts: [CoverageMapping.FunctionKey: [UInt64]]
    ) {
        self.init(
            mapping: mapping, executableLines: report.executableLines, coveredLines: report.coveredLines,
            profileCounts: profileCounts
        )
    }
}

/// Reads the lines many scopes ran from one image's mapping. Each trusted file is split once into
/// blocks of lines no region crosses, so a scope's lines cost what the code it ran does, not the
/// size of the files that code is in.
struct CoverageLineReader {
    private typealias Block = (file: Int, regions: [(function: Int, region: CoverageMapping.Region)])

    let mapping: CoverageMapping
    private var blocks: [Block] = []
    private var blocksByFunction: [Int: [Int]] = [:]

    init(_ verified: VerifiedCoverageMapping) {
        mapping = verified.mapping
        for file in verified.verifiedFiles {
            var block: Block = (file, [])
            // The last line any region of the block reaches: an outer region can end after a later, nested one.
            var lastLine = 0
            for entry in mapping.orderedRegions(file: file) {
                if entry.region.lineStart > lastLine {
                    append(block)
                    block.regions = []
                }
                block.regions.append(entry)
                lastLine = max(lastLine, entry.region.lineEnd)
            }
            append(block)
        }
    }

    private mutating func append(_ block: Block) {
        guard !block.regions.isEmpty else { return }
        for function in Set(block.regions.map(\.function)) {
            blocksByFunction[function, default: []].append(blocks.count)
        }
        blocks.append(block)
    }

    /// The lines that ran per file path, given the counter values of the functions that ran.
    func coveredLines(counts: [Int: [UInt64]]) -> [String: IndexSet] {
        var result: [String: IndexSet] = [:]
        for index in Set(counts.keys.flatMap { blocksByFunction[$0] ?? [] }) {
            let block = blocks[index]
            let covered = mapping.lines(ordered: block.regions, counts: counts).filter { $0.value > 0 }.keys
            guard !covered.isEmpty else { continue }
            result[mapping.files[block.file], default: IndexSet()].formUnion(IndexSet(integers: covered))
        }
        return result
    }
}

extension CoverageObserverOutput {
    /// The lines a record ran, per file, for the files its images' mappings are trusted for.
    func lines(of record: Record, readers: [String: CoverageLineReader]) -> [String: IndexSet] {
        var result: [String: IndexSet] = [:]
        for (imageIndex, counters) in record.counters {
            guard let image = images[imageIndex], let reader = readers[image.path],
                  let deltas = record.deltas[imageIndex], deltas.count == counters.count
            else { continue }
            var counts: [Int: [UInt64]] = [:]
            for (counter, delta) in zip(counters, deltas) {
                guard let owner = image.function(owning: Int(counter)),
                      let function = reader.mapping.functionIndex[.init(reference: owner.reference, hash: owner.hash)]
                else { continue }
                counts[function, default: Array(repeating: 0, count: owner.count)][Int(counter) - owner.first] = delta
            }
            result.merge(reader.coveredLines(counts: counts)) { $0.union($1) }
        }
        return result
    }
}

extension CoverageObserverOutput.Image {
    /// The function a counter belongs to: `functions` is ascending by first counter.
    func function(owning counter: Int) -> ProfileData.FunctionCounters? {
        var low = 0
        var high = functions.count - 1
        while low <= high {
            let middle = (low + high) / 2
            let candidate = functions[middle]
            if counter < candidate.first {
                high = middle - 1
            } else if counter >= candidate.first + candidate.count {
                low = middle + 1
            } else {
                return candidate
            }
        }
        return nil
    }
}
