import Foundation

public enum AVCC {
    /// An AVCDecoderConfigurationRecord (ISO 14496-15) with one SPS and one PPS, both without
    /// start codes, and 4-byte NAL lengths. WebCodecs takes it as `description`.
    public static func decoderConfiguration(sps: Data, pps: Data) -> Data? {
        guard sps.count >= 4, sps.count <= 0xFFFF, pps.count <= 0xFFFF, !pps.isEmpty else { return nil }
        let s = [UInt8](sps)
        var d = Data([1, s[1], s[2], s[3], 0xFF, 0xE1])
        d.append(contentsOf: [UInt8(sps.count >> 8), UInt8(sps.count & 0xFF)])
        d.append(sps)
        d.append(1)
        d.append(contentsOf: [UInt8(pps.count >> 8), UInt8(pps.count & 0xFF)])
        d.append(pps)
        return d
    }

    /// The codec string WebCodecs needs, such as "avc1.42c01f", from the SPS's profile,
    /// constraint flags and level.
    public static func codecString(sps: Data) -> String? {
        guard sps.count >= 4 else { return nil }
        let s = [UInt8](sps)
        return String(format: "avc1.%02x%02x%02x", s[1], s[2], s[3])
    }
}
