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

extension CoverageObserverOutput {
    /// The lines a record ran, per file, for the files its images' mappings are trusted for.
    func lines(of record: Record, mappings: [String: VerifiedCoverageMapping]) -> [String: IndexSet] {
        var result: [String: IndexSet] = [:]
        for (imageIndex, counters) in record.counters {
            guard let image = images[imageIndex], let verified = mappings[image.path],
                  let deltas = record.deltas[imageIndex], deltas.count == counters.count
            else { continue }
            let mapping = verified.mapping
            var counts: [Int: [UInt64]] = [:]
            var files: Set<Int> = []
            for (counter, delta) in zip(counters, deltas) {
                guard let owner = image.function(owning: Int(counter)),
                      let function = mapping.functionIndex[.init(reference: owner.reference, hash: owner.hash)]
                else { continue }
                if counts[function] == nil {
                    counts[function] = Array(repeating: 0, count: owner.count)
                    files.formUnion(mapping.functions[function].regions.map(\.file))
                }
                counts[function]?[Int(counter) - owner.first] = delta
            }
            for file in files where verified.verifiedFiles.contains(file) {
                let covered = mapping.lines(file: file, counts: counts).filter { $0.value > 0 }.keys
                guard !covered.isEmpty else { continue }
                result[mapping.files[file], default: IndexSet()].formUnion(IndexSet(integers: covered))
            }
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
