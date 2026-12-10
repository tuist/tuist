#if canImport(Compression)
    import Compression
#endif
import Foundation

/// Raw DEFLATE (no zlib header), what the server inflates for request bodies and uploads. Apple's
/// Compression framework writes it; elsewhere the data goes as stored blocks, which every inflater
/// reads, uncompressed.
public enum RawDeflate {
    public static func deflate(_ data: Data) -> Data {
        #if canImport(Compression)
            var compressed = Data()
            if let filter = try? OutputFilter(.compress, using: .zlib, writingTo: { compressed.append($0 ?? Data()) }),
               (try? filter.write(data)) != nil, (try? filter.finalize()) != nil
            {
                return compressed
            }
        #endif
        var output = Data()
        var offset = 0
        repeat {
            let length = min(65535, data.count - offset)
            let final: UInt8 = offset + length >= data.count ? 1 : 0
            output.append(final)
            output.append(contentsOf: [
                UInt8(length & 0xFF),
                UInt8(length >> 8),
                UInt8(~length & 0xFF),
                UInt8((~length >> 8) & 0xFF),
            ])
            output.append(data.subdata(in: data.startIndex + offset ..< data.startIndex + offset + length))
            offset += length
        } while offset < data.count
        return output
    }
}
