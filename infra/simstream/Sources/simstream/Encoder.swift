import CoreMedia
import Foundation
import SimEngine
import SimstreamCore
import VideoToolbox

/// Hardware H.264 with low-latency rate control and no B-frames. Output is AVCC: NAL units with
/// 4-byte big-endian lengths, plus an avcC record whenever the parameter sets change, which both
/// WebCodecs (`description`) and CMVideoFormatDescription accept.
final class Encoder {
    private var session: VTCompressionSession?
    private var lastConfig = Data()
    private var inFlight = 0
    private let lock = NSLock()
    var forceKeyFrame = true
    /// (avcC or nil, frame AVCC, isKeyFrame, capture time in microseconds on the daemon's clock)
    var onPacket: ((Data?, Data, Bool, UInt64) -> Void)?

    init(width: Int, height: Int, fps: Int, bitrateMbps: Double) throws {
        let spec = [
            kVTVideoEncoderSpecification_EnableLowLatencyRateControl: true,
            kVTVideoEncoderSpecification_RequireHardwareAcceleratedVideoEncoder: true,
        ] as CFDictionary
        var s: VTCompressionSession?
        let st = VTCompressionSessionCreate(
            allocator: nil, width: Int32(width), height: Int32(height), codecType: kCMVideoCodecType_H264,
            encoderSpecification: spec, imageBufferAttributes: nil, compressedDataAllocator: nil,
            outputCallback: nil, refcon: nil, compressionSessionOut: &s)
        guard st == noErr, let s else { throw err("VTCompressionSessionCreate failed: \(st)") }
        let props: [CFString: Any] = [
            kVTCompressionPropertyKey_RealTime: true,
            // High (CABAC, 8x8 transforms) keeps scrolling text sharper than Baseline at the same bitrate;
            // without frame reordering it adds no delay. WebCodecs and VideoToolbox both decode it.
            kVTCompressionPropertyKey_ProfileLevel: kVTProfileLevel_H264_High_AutoLevel,
            kVTCompressionPropertyKey_AllowFrameReordering: false,
            kVTCompressionPropertyKey_ExpectedFrameRate: fps,
            kVTCompressionPropertyKey_AverageBitRate: Int(bitrateMbps * 1_000_000),
            kVTCompressionPropertyKey_MaxKeyFrameIntervalDuration: 10,
        ]
        for (k, v) in props {
            let r = VTSessionSetProperty(s, key: k, value: v as CFTypeRef)
            if r != noErr { log("[enc] \(k) rejected: \(r)") }
        }
        VTCompressionSessionPrepareToEncodeFrames(s)
        session = s
    }

    /// Drops the frame when two are already encoding, so a slow encoder sheds frames
    /// instead of building a queue that adds latency.
    func encode(_ pb: CVPixelBuffer) {
        guard let session else { return }
        lock.lock()
        if inFlight >= 2 { lock.unlock(); return }
        inFlight += 1
        let key = forceKeyFrame
        forceKeyFrame = false
        lock.unlock()
        let pts = CMTime(value: Int64(nowMs() * 1000), timescale: 1_000_000)
        let opts = key ? [kVTEncodeFrameOptionKey_ForceKeyFrame: true] as CFDictionary : nil
        let st = VTCompressionSessionEncodeFrame(
            session, imageBuffer: pb, presentationTimeStamp: pts, duration: .invalid,
            frameProperties: opts, infoFlagsOut: nil
        ) { [weak self] status, _, sbuf in
            guard let self else { return }
            self.lock.lock(); self.inFlight -= 1; self.lock.unlock()
            guard status == noErr, let sbuf else {
                if status != noErr { log("[enc] frame failed: \(status)") }
                return
            }
            self.emit(sbuf)
        }
        if st != noErr {
            lock.lock(); inFlight -= 1; lock.unlock()
            log("[enc] encode failed: \(st)")
        }
    }

    private func emit(_ sbuf: CMSampleBuffer) {
        let attachments = CMSampleBufferGetSampleAttachmentsArray(sbuf, createIfNecessary: false) as? [[CFString: Any]]
        let isKey = !(attachments?.first?[kCMSampleAttachmentKey_NotSync] as? Bool ?? false)
        var config: Data?
        if isKey, let fmt = CMSampleBufferGetFormatDescription(sbuf), let avcC = Self.avcC(fmt), avcC != lastConfig {
            lastConfig = avcC
            config = avcC
        }
        guard let block = CMSampleBufferGetDataBuffer(sbuf) else { return }
        var length = 0
        var ptr: UnsafeMutablePointer<CChar>?
        guard CMBlockBufferGetDataPointer(block, atOffset: 0, lengthAtOffsetOut: nil, totalLengthOut: &length,
                                          dataPointerOut: &ptr) == noErr, let ptr else { return }
        let pts = CMSampleBufferGetPresentationTimeStamp(sbuf)
        onPacket?(config, Data(bytes: ptr, count: length), isKey, UInt64(max(0, pts.value)))
    }

    var currentConfig: Data { lastConfig }

    static func avcC(_ fmt: CMFormatDescription) -> Data? {
        var sets: [Data] = []
        for i in 0..<2 {
            var p: UnsafePointer<UInt8>?
            var n = 0
            guard CMVideoFormatDescriptionGetH264ParameterSetAtIndex(
                fmt, parameterSetIndex: i, parameterSetPointerOut: &p, parameterSetSizeOut: &n,
                parameterSetCountOut: nil, nalUnitHeaderLengthOut: nil) == noErr, let p else { return nil }
            sets.append(Data(bytes: p, count: n))
        }
        return AVCC.decoderConfiguration(sps: sets[0], pps: sets[1])
    }

    func invalidate() {
        if let session { VTCompressionSessionInvalidate(session) }
        session = nil
    }
}
