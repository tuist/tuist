#if canImport(CryptoKit)
    import CryptoKit
#else
    import Crypto
#endif
import Foundation
#if os(Windows)
    import CWindowsZlib
#elseif !canImport(Darwin)
    import ZIPFoundation
#endif

/// The parts of LLVM's profile instrumentation the coverage readers share: the function records of
/// `__llvm_prf_data`, the names of `__llvm_prf_names`, and the counters a raw profile (`.profraw`) holds.
public enum ProfileData {
    /// The counters one function owns: `count` of them from `first`, in the image's counters
    /// section. `reference` and `hash` are what the coverage mapping knows the function by.
    public struct FunctionCounters: Equatable, Sendable {
        public var reference: UInt64
        public var hash: UInt64
        public var first: Int
        public var count: Int

        public init(reference: UInt64, hash: UInt64, first: Int, count: Int) {
            self.reference = reference
            self.hash = hash
            self.first = first
            self.count = count
        }
    }

    /// `__llvm_prf_names`: repeated `[uleb128 uncompressed size][uleb128 compressed size][bytes]`,
    /// the bytes zlib-compressed when the compressed size is not zero, holding names separated
    /// by `0x01`.
    public static func parseNames(_ data: Data) -> [String] {
        var reader = ByteReader(data)
        var names: [String] = []
        while !reader.isAtEnd {
            guard let uncompressed = reader.uleb128(), let compressed = reader.uleb128() else { break }
            let chunk: Data?
            if compressed > 0 {
                chunk = reader.bytes(Int(compressed)).flatMap { Self.inflate($0) }
            } else {
                chunk = reader.bytes(Int(uncompressed))
            }
            guard let chunk else { break }
            names += chunk.split(separator: 0x01).compactMap { String(data: Data($0), encoding: .utf8) }
        }
        return names
    }

    /// The key `__llvm_prf_data` refers to a name by: the low 64 bits of its MD5, little endian.
    public static func nameReference(_ name: String) -> UInt64 {
        let digest = Array(Insecure.MD5.hash(data: Data(name.utf8)))
        return digest.prefix(8).enumerated().reduce(UInt64(0)) { $0 | UInt64($1.element) << (8 * UInt64($1.offset)) }
    }

    /// The record sizes `__llvm_prf_data` has had: `u64 NameRef, u64 FuncHash, iptr CounterPtr, …, u32 NumCounters`
    /// at a layout that changed across LLVM versions (a bitmap pointer was added, and the counter pointer became
    /// relative to the record).
    static let layouts: [(recordSize: Int, countOffset: Int)] = [(72, 56), (64, 48), (56, 40), (48, 40)]

    /// Each known layout is tried and the one whose records land inside the counters section wins.
    public static func functionCounters(
        data: Data,
        dataAddress: UInt64,
        countersAddress: UInt64,
        countersSize: Int
    ) -> [FunctionCounters] {
        recordLayout(data: data, dataAddress: dataAddress, countersAddress: countersAddress, countersSize: countersSize)?
            .functions ?? []
    }

    /// `functionCounters`, with the size of the records of the layout that won.
    static func recordLayout(
        data: Data,
        dataAddress: UInt64,
        countersAddress: UInt64,
        countersSize: Int
    ) -> (recordSize: Int, functions: [FunctionCounters])? {
        let totalCounters = countersSize / 8
        for layout in layouts where data.count % layout.recordSize == 0 && !data.isEmpty {
            for relative in [true, false] {
                var result: [FunctionCounters] = []
                var claimed = 0
                var valid = true
                for record in 0 ..< data.count / layout.recordSize {
                    let offset = record * layout.recordSize
                    let counterPointer = Int64(bitPattern: data.load(at: offset + 16) as UInt64)
                    let count = Int(data.load(at: offset + layout.countOffset) as UInt32)
                    if count == 0, counterPointer == 0 { continue }
                    let address = relative
                        ? Int64(bitPattern: dataAddress) &+ Int64(offset) &+ counterPointer
                        : counterPointer
                    let distance = address &- Int64(bitPattern: countersAddress)
                    guard distance >= 0, distance % 8 == 0, count <= 1 << 24 else { valid = false; break }
                    let first = Int(distance / 8)
                    guard first + count <= totalCounters else { valid = false; break }
                    result.append(FunctionCounters(
                        reference: data.load(at: offset), hash: data.load(at: offset + 8), first: first, count: count
                    ))
                    claimed += count
                }
                if valid, claimed > 0, claimed * 2 >= totalCounters { return (layout.recordSize, result) }
            }
        }
        return nil
    }

    public static func functionByCounter(functions: [FunctionCounters], names: [String], countersSize: Int) -> [String?] {
        var byReference: [UInt64: String] = [:]
        for name in names {
            byReference[nameReference(name)] = name
        }
        var result: [String?] = Array(repeating: nil, count: countersSize / 8)
        for function in functions {
            let name = byReference[function.reference]
            for counter in function.first ..< function.first + function.count {
                result[counter] = name
            }
        }
        return result
    }

    /// A text profile lists each function as its name, `# Func Hash:` and the hash, `# Num
    /// Counters:` and how many, `# Counter Values:` and one value per line.
    public static func counts(text: String) -> [CoverageMapping.FunctionKey: [UInt64]] {
        var result: [CoverageMapping.FunctionKey: [UInt64]] = [:]
        let lines = text.split(separator: "\n", omittingEmptySubsequences: false)
        var index = 0
        while index + 5 < lines.count {
            guard lines[index + 1].hasPrefix("# Func Hash:"), let hash = UInt64(lines[index + 2]),
                  lines[index + 3].hasPrefix("# Num Counters:"), let count = Int(lines[index + 4]),
                  index + 5 + count < lines.count
            else {
                index += 1
                continue
            }
            let key = CoverageMapping.FunctionKey(
                reference: nameReference(String(lines[index])), hash: hash
            )
            result[key] = lines[(index + 6) ..< (index + 6 + count)].map { UInt64($0) ?? 0 }
            index += 6 + count
        }
        return result
    }

    /// zlib stream (two header bytes, then raw DEFLATE).
    public static func inflate(_ data: Data) -> Data? {
        guard data.count > 2 else { return nil }
        #if canImport(Darwin)
            return try? (data.dropFirst(2) as NSData).decompressed(using: .zlib) as Data
        #elseif os(Windows)
            guard let size = uInt(exactly: data.count) else { return nil }
            var stream = z_stream()
            guard inflateInit_(&stream, ZLIB_VERSION, Int32(MemoryLayout<z_stream>.size)) == Z_OK else { return nil }
            defer { inflateEnd(&stream) }
            return data.withUnsafeBytes { input in
                stream.next_in = UnsafeMutablePointer(mutating: input.bindMemory(to: Bytef.self).baseAddress)
                stream.avail_in = size
                var result = Data()
                var buffer = [UInt8](repeating: 0, count: 64 * 1024)
                while true {
                    let status = buffer.withUnsafeMutableBufferPointer { output in
                        stream.next_out = output.baseAddress
                        stream.avail_out = uInt(output.count)
                        return CWindowsZlib.inflate(&stream, Z_NO_FLUSH)
                    }
                    result.append(contentsOf: buffer.prefix(buffer.count - Int(stream.avail_out)))
                    if status == Z_STREAM_END { return result }
                    guard status == Z_OK else { return nil }
                }
            }
        #else
            let deflated = Data(data.dropFirst(2))
            var inflated = Data()
            do {
                _ = try Data.decompress(
                    size: Int64(deflated.count), bufferSize: 64 * 1024, skipCRC32: true,
                    // The inflater asks for whole buffers, the last running past the end.
                    provider: { position, size in
                        let start = min(Int(position), deflated.count)
                        return deflated.subdata(in: start ..< min(start + size, deflated.count))
                    },
                    consumer: { inflated.append($0) }
                )
            } catch { return nil }
            return inflated
        #endif
    }

    /// The counter values a raw profile (`.profraw`) holds for the image `object` describes, or nil when the profile
    /// was written by another image. The counters section of a raw profile is the image's own, copied as the process
    /// exited, so its indices are the image's counter indices. Its header has grown with LLVM's versions, so the data
    /// records are found by the image's first record, which every profile of the image starts its data with.
    public static func counters(rawProfile profile: Data, object: ObjectFile.Profiling) -> [UInt64]? {
        let magic: UInt64 = 0xFF6C_7072_6F66_7281
        guard profile.count >= 48, profile.load(at: 0) as UInt64 == magic,
              object.data.count >= 16, object.records > 0
        else { return nil }
        let binaryIDsSize = Int(profile.load(at: 16) as UInt64)
        let recordCount = Int(profile.load(at: 24) as UInt64)
        let paddingBeforeCounters = Int(profile.load(at: 32) as UInt64)
        let counterCount = Int(profile.load(at: 40) as UInt64)
        guard recordCount == object.records, counterCount == object.counters,
              binaryIDsSize >= 0, binaryIDsSize < profile.count
        else { return nil }
        let signature = object.data.prefix(16)
        let recordSize = object.data.count / object.records
        var start: Int?
        var offset = 48
        while offset + 16 <= min(profile.count, 512 + binaryIDsSize) {
            if profile[profile.startIndex + offset ..< profile.startIndex + offset + 16].elementsEqual(signature) {
                start = offset
                break
            }
            offset += 8
        }
        guard let start else { return nil }
        let counters = start + recordCount * recordSize + paddingBeforeCounters
        guard counters >= 0, counters + counterCount * 8 <= profile.count else { return nil }
        return (0 ..< counterCount).map { profile.load(at: counters + $0 * 8) }
    }
}

/// The sections of an executable, ELF or (where MachO imports) 64-bit Mach-O, by name, with the address each is
/// loaded at.
public enum ObjectFile {
    public struct Section {
        public let data: Data
        public let address: UInt64

        public init(data: Data, address: UInt64) {
            self.data = data
            self.address = address
        }
    }

    /// What profiling needs from an image: its function records and how many counters it has.
    public struct Profiling {
        public let data: Data
        public let records: Int
        public let counters: Int
        public let functions: [ProfileData.FunctionCounters]
    }

    public static func profiling(of image: Data) -> Profiling? {
        let sections = sections(of: image, named: ["__llvm_prf_data", "__llvm_prf_cnts"])
        guard let data = sections["__llvm_prf_data"], let counters = sections["__llvm_prf_cnts"] else { return nil }
        guard let layout = ProfileData.recordLayout(
            data: data.data, dataAddress: data.address, countersAddress: counters.address,
            countersSize: counters.data.count
        ) else { return nil }
        return Profiling(
            data: data.data, records: data.data.count / layout.recordSize, counters: counters.data.count / 8,
            functions: layout.functions
        )
    }

    public static func sections(of image: Data, named names: Set<String>) -> [String: Section] {
        if image.prefix(4).elementsEqual([0x7F, 0x45, 0x4C, 0x46]) { return elfSections(of: image, named: names) }
        #if canImport(MachO)
            return CoverageMapping.sections(of: image, named: names)
        #else
            return [:]
        #endif
    }

    private static func elfSections(of image: Data, named names: Set<String>) -> [String: Section] {
        // ELFCLASS64, little endian.
        guard image.count >= 64, image[image.startIndex + 4] == 2, image[image.startIndex + 5] == 1 else { return [:] }
        let headersOffset = Int(image.load(at: 0x28) as UInt64)
        let headerSize = Int(image.load(at: 0x3A) as UInt16)
        let headerCount = Int(image.load(at: 0x3C) as UInt16)
        let namesIndex = Int(image.load(at: 0x3E) as UInt16)
        guard headerSize >= 64, namesIndex < headerCount, image.range(
            offset: UInt64(headersOffset), size: UInt64(headerSize) * UInt64(headerCount)
        ) != nil else { return [:] }
        struct Header {
            let name: Int, type: UInt32, flags: UInt64, address: UInt64, offset: UInt64, size: UInt64
        }
        func header(_ index: Int) -> Header {
            let base = headersOffset + index * headerSize
            return Header(
                name: Int(image.load(at: base) as UInt32), type: image.load(at: base + 4), flags: image.load(at: base + 8),
                address: image.load(at: base + 16), offset: image.load(at: base + 24), size: image.load(at: base + 32)
            )
        }
        let table = header(namesIndex)
        guard let tableRange = image.range(offset: table.offset, size: table.size) else { return [:] }
        var result: [String: Section] = [:]
        for index in 0 ..< headerCount {
            let section = header(index)
            let start = tableRange.lowerBound + section.name
            guard section.name < tableRange.count,
                  let end = image[(image.startIndex + start) ..< (image.startIndex + tableRange.upperBound)].firstIndex(of: 0)
            else { continue }
            let name = String(decoding: image[(image.startIndex + start) ..< end], as: UTF8.self)
            // SHT_NOBITS has no bytes in the file; SHF_COMPRESSED holds a compressed copy this reader doesn't inflate.
            guard names.contains(name), section.type != 8, section.flags & 0x800 == 0,
                  let range = image.range(offset: section.offset, size: section.size)
            else { continue }
            result[name] = Section(
                data: image.subdata(in: image.startIndex + range.lowerBound ..< image.startIndex + range.upperBound),
                address: section.address
            )
        }
        return result
    }
}

public struct ByteReader {
    private let data: Data
    public private(set) var position: Int

    public init(_ data: Data) {
        self.data = data
        position = data.startIndex
    }

    public var isAtEnd: Bool { position >= data.endIndex }

    public mutating func u8() -> UInt8? {
        guard position < data.endIndex else { return nil }
        defer { position += 1 }
        return data[position]
    }

    public mutating func u32() -> UInt32? {
        guard position + 4 <= data.endIndex else { return nil }
        defer { position += 4 }
        return data.load(at: position - data.startIndex)
    }

    public mutating func u32Array(_ count: Int) -> [UInt32]? {
        guard count >= 0, position + count * 4 <= data.endIndex else { return nil }
        return (0 ..< count).compactMap { _ in u32() }
    }

    public mutating func u64Array(_ count: Int) -> [UInt64]? {
        guard count >= 0, position + count * 8 <= data.endIndex else { return nil }
        defer { position += count * 8 }
        return (0 ..< count).map { data.load(at: position - data.startIndex + $0 * 8) }
    }

    public mutating func bytes(_ count: Int) -> Data? {
        guard count >= 0, position + count <= data.endIndex else { return nil }
        defer { position += count }
        return data.subdata(in: position ..< position + count)
    }

    public mutating func string() -> String? {
        guard let length = u32(), let bytes = bytes(Int(length)) else { return nil }
        return String(data: bytes, encoding: .utf8)
    }

    public mutating func uleb128() -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while let byte = u8() {
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { return result }
            shift += 7
            if shift > 63 { return nil }
        }
        return nil
    }
}

extension Data {
    public func load<T: FixedWidthInteger>(at offset: Int) -> T {
        var value: T = 0
        let start = startIndex + offset
        guard offset >= 0, start + MemoryLayout<T>.size <= endIndex else { return 0 }
        Swift.withUnsafeMutableBytes(of: &value) { $0.copyBytes(from: self[start ..< start + MemoryLayout<T>.size]) }
        return T(littleEndian: value)
    }
}
