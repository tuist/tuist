// Writes a `simctl io recordVideo` MP4 again so that it plays for as long
// as it recorded: `hold_last_frame <in> <out>`. simctl writes a frame only
// when the screen changes, so its frames end at the screen's last change: a
// still screen recorded for 7 s played 0.067 s (iOS 27.3, 2026-12-23). Its
// edit list does hold the recording's length, which AVFoundation reads as the
// asset's duration, but players stop after the last frame. So the frames are
// encoded again, each held until the next and the last until that length.
// Prints the length in seconds.
import AVFoundation

let arguments = CommandLine.arguments
let source = AVURLAsset(url: URL(fileURLWithPath: arguments[1]))
let destination = URL(fileURLWithPath: arguments[2])

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("\(message)\n".utf8))
    exit(1)
}

func hold() async throws -> Double {
    let length = try await source.load(.duration)
    guard let track = try await source.loadTracks(withMediaType: .video).first else { fail("The recording has no video.") }
    let (size, transform) = try await track.load(.naturalSize, .preferredTransform)

    let reader = try AVAssetReader(asset: source)
    let frames = AVAssetReaderTrackOutput(
        track: track,
        outputSettings: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
    )
    reader.add(frames)

    try? FileManager.default.removeItem(at: destination)
    let writer = try AVAssetWriter(outputURL: destination, fileType: .mp4)
    writer.shouldOptimizeForNetworkUse = true
    // With the encoder's default key frames, each repeat of a still frame
    // took about 10 KB, so 7 s of a still screen grew from simctl's 86 KB to
    // 651 KB. A key frame every 10 s and quality 0.6 made it 77 KB, and 5
    // minutes 14 MB against simctl's 88 MB, with text as sharp (2026-12-23).
    let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
        AVVideoCodecKey: AVVideoCodecType.h264,
        AVVideoWidthKey: size.width,
        AVVideoHeightKey: size.height,
        AVVideoCompressionPropertiesKey: [
            AVVideoQualityKey: 0.6,
            AVVideoMaxKeyFrameIntervalDurationKey: 10,
        ],
    ])
    input.transform = transform
    input.expectsMediaDataInRealTime = false
    writer.add(input)

    guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
    guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    writer.startSession(atSourceTime: .zero)

    func append(_ sample: CMSampleBuffer) async throws {
        while !input.isReadyForMoreMediaData { try await Task.sleep(nanoseconds: 1_000_000) }
        guard input.append(sample) else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    // A still screen repeats its frame every `step` until the next change and
    // the end. Chrome guessed the last frame's duration from the gaps between
    // frames, so one repeat at the end left a still recording "playing" for
    // its whole length again (Chrome 159, 2026-12-23).
    let step = CMTime(value: 1, timescale: 10)
    var last: CMSampleBuffer?
    var shown = CMTime.zero
    func hold(until time: CMTime) async throws {
        guard let last else { return }
        while CMTimeAdd(shown, step) < time {
            shown = CMTimeAdd(shown, step)
            var timing = CMSampleTimingInfo(duration: .invalid, presentationTimeStamp: shown, decodeTimeStamp: .invalid)
            var repeated: CMSampleBuffer?
            CMSampleBufferCreateCopyWithNewTiming(
                allocator: nil, sampleBuffer: last, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
                sampleBufferOut: &repeated
            )
            guard let repeated else { fail("The frame could not be repeated.") }
            try await append(repeated)
        }
    }

    while let sample = frames.copyNextSampleBuffer() {
        guard CMSampleBufferGetImageBuffer(sample) != nil else { continue }
        let time = CMSampleBufferGetPresentationTimeStamp(sample)
        try await hold(until: time)
        try await append(sample)
        last = sample
        shown = time
    }
    guard reader.status == .completed, last != nil else { throw reader.error ?? CocoaError(.fileReadCorruptFile) }
    let end = max(length, shown)
    try await hold(until: end)
    input.markAsFinished()
    writer.endSession(atSourceTime: end)
    await writer.finishWriting()
    guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    return end.seconds
}

let done = DispatchSemaphore(value: 0)
Task {
    do { print(try await hold()) } catch { fail("Writing the recording again failed: \(error)") }
    done.signal()
}
done.wait()
