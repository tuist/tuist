#if os(macOS)
    import AppKit
    import AVFoundation
    import CoreImage
    import CoreMedia
    import Foundation

    /// Writes what the simulator window shows to a QuickTime movie, as Device Hub's Record button does.
    ///
    /// It encodes the frames the window already decoded rather than copying simstream's H.264: simstream sends a
    /// keyframe at most every 10 seconds, so a copy could not start when the user presses Record. Frames are timed by
    /// when they arrived; simstream sends one only when the screen changes (and every 100 ms otherwise), so a still
    /// screen holds its frame for as long as it stayed still.
    final class SimulatorScreenRecorder: @unchecked Sendable {
        let url: URL
        private let writer: AVAssetWriter
        private let transform: CGAffineTransform
        private var input: AVAssetWriterInput?
        private var adaptor: AVAssetWriterInputPixelBufferAdaptor?
        private var size: (width: Int, height: Int)?
        private var last: CVImageBuffer?
        private var lastTime: CMTime = .invalid
        /// The first frame written, for the thumbnail.
        private(set) var poster: CVImageBuffer?

        /// `rotation` is the counterclockwise degrees the device is turned on screen when recording starts.
        init(url: URL, rotation: CGFloat) throws {
            self.url = url
            writer = try AVAssetWriter(outputURL: url, fileType: .mov)
            transform = CGAffineTransform(rotationAngle: -rotation * .pi / 180)
        }

        func append(_ image: CVImageBuffer) {
            let width = CVPixelBufferGetWidth(image), height = CVPixelBufferGetHeight(image)
            if input == nil {
                let input = AVAssetWriterInput(mediaType: .video, outputSettings: [
                    AVVideoCodecKey: AVVideoCodecType.h264,
                    AVVideoWidthKey: width,
                    AVVideoHeightKey: height,
                ])
                input.expectsMediaDataInRealTime = true
                input.transform = transform
                guard writer.canAdd(input) else { return }
                writer.add(input)
                adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: input, sourcePixelBufferAttributes: nil)
                guard writer.startWriting() else { return }
                writer.startSession(atSourceTime: Self.now())
                self.input = input
                size = (width, height)
                poster = image
            }
            // A resized stream (another simulator joined the Mac) keeps the recording's size; its frames are skipped.
            guard let input, let adaptor, size?.width == width, size?.height == height,
                  input.isReadyForMoreMediaData
            else { return }
            let time = Self.now()
            guard !lastTime.isValid || time > lastTime else { return }
            if adaptor.append(image, withPresentationTime: time) {
                last = image
                lastTime = time
            }
        }

        /// Ends the movie at this moment, repeating the last frame so a still screen at the end still counts.
        func finish(_ completion: @escaping @Sendable (URL?) -> Void) {
            guard let input else {
                writer.cancelWriting()
                try? FileManager.default.removeItem(at: url)
                completion(nil)
                return
            }
            let time = Self.now()
            if let last, let adaptor, input.isReadyForMoreMediaData, time > lastTime {
                _ = adaptor.append(last, withPresentationTime: time)
            }
            input.markAsFinished()
            writer.endSession(atSourceTime: time)
            let writer = writer, url = url
            writer.finishWriting { completion(writer.status == .completed ? url : nil) }
        }

        private static func now() -> CMTime { CMClockGetTime(CMClockGetHostTimeClock()) }
    }

    /// The thumbnail a screenshot or recording leaves in the window's corner, as macOS and Device Hub do: it slides
    /// in, stays a few seconds, opens the file when clicked and can be dragged out as the file.
    final class CaptureThumbnailView: NSView, NSDraggingSource {
        private let url: URL
        private let imageLayer = CALayer()
        private var dragged = false
        private var dismissTimer: Timer?
        var onDismiss: (() -> Void)?

        init(image: CGImage, url: URL, isMovie: Bool) {
            self.url = url
            super.init(frame: .zero)
            wantsLayer = true
            layer?.cornerRadius = 8
            layer?.cornerCurve = .continuous
            layer?.borderWidth = 1
            layer?.borderColor = NSColor.white.withAlphaComponent(0.6).cgColor
            layer?.backgroundColor = NSColor.black.cgColor
            layer?.shadowOpacity = 0.35
            layer?.shadowRadius = 8
            layer?.shadowOffset = CGSize(width: 0, height: -2)
            layer?.masksToBounds = false
            imageLayer.contents = image
            imageLayer.contentsGravity = .resizeAspectFill
            imageLayer.cornerRadius = 8
            imageLayer.cornerCurve = .continuous
            imageLayer.masksToBounds = true
            layer?.addSublayer(imageLayer)
            if isMovie {
                let badge = NSImageView(image: NSImage(systemSymbolName: "play.circle.fill", accessibilityDescription: "Movie")
                    ?? NSImage())
                badge.symbolConfiguration = NSImage.SymbolConfiguration(pointSize: 22, weight: .regular)
                badge.contentTintColor = .white
                badge.translatesAutoresizingMaskIntoConstraints = false
                addSubview(badge)
                NSLayoutConstraint.activate([
                    badge.centerXAnchor.constraint(equalTo: centerXAnchor),
                    badge.centerYAnchor.constraint(equalTo: centerYAnchor),
                ])
            }
            toolTip = url.lastPathComponent
        }

        @available(*, unavailable)
        required init?(coder _: NSCoder) { fatalError("init(coder:) has not been implemented") }

        override func layout() {
            super.layout()
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            imageLayer.frame = bounds
            CATransaction.commit()
        }

        /// Slides in from the right edge of `container` and leaves after five seconds.
        func present(in container: NSView, size: NSSize, margin: CGFloat) {
            let target = NSRect(
                x: container.bounds.maxX - size.width - margin,
                y: margin,
                width: size.width,
                height: size.height
            )
            frame = target.offsetBy(dx: size.width + margin * 2, dy: 0)
            autoresizingMask = [.minXMargin, .maxYMargin]
            container.addSubview(self)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.3
                context.timingFunction = CAMediaTimingFunction(name: .easeOut)
                animator().frame = target
            }
            dismissTimer = Timer.scheduledTimer(withTimeInterval: 5, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            }
        }

        func dismiss() {
            dismissTimer?.invalidate()
            dismissTimer = nil
            guard let container = superview else { return }
            let away = frame.offsetBy(dx: container.bounds.maxX - frame.minX, dy: 0)
            NSAnimationContext.runAnimationGroup { context in
                context.duration = 0.25
                context.timingFunction = CAMediaTimingFunction(name: .easeIn)
                animator().frame = away
            } completionHandler: { [weak self] in
                MainActor.assumeIsolated {
                    self?.removeFromSuperview()
                    self?.onDismiss?()
                }
            }
        }

        override func acceptsFirstMouse(for _: NSEvent?) -> Bool { true }

        override func mouseDown(with _: NSEvent) {
            dragged = false
            dismissTimer?.invalidate()
        }

        override func mouseDragged(with event: NSEvent) {
            guard !dragged else { return }
            dragged = true
            let item = NSDraggingItem(pasteboardWriter: url as NSURL)
            item.setDraggingFrame(bounds, contents: imageLayer.contents)
            beginDraggingSession(with: [item], event: event, source: self)
        }

        override func mouseUp(with _: NSEvent) {
            guard !dragged else { return }
            NSWorkspace.shared.open(url)
            dismiss()
        }

        func draggingSession(_: NSDraggingSession, sourceOperationMaskFor _: NSDraggingContext) -> NSDragOperation {
            .copy
        }

        func draggingSession(_: NSDraggingSession, endedAt _: NSPoint, operation: NSDragOperation) {
            guard operation == [] else { return dismiss() }
            dismissTimer = Timer.scheduledTimer(withTimeInterval: 3, repeats: false) { [weak self] _ in
                MainActor.assumeIsolated { self?.dismiss() }
            }
        }
    }
#endif
