import AppKit
import CoreMedia
import CoreVideo
import Metal
import ScreenCaptureKit

/// What's behind another app's window, live: the screen around it captured
/// without that window (or any of ours), over and over, for covering the
/// real window while it's held. A single still capture would freeze
/// whatever plays there (a video, say) for the whole drag.
///
/// The frames are screenshots, several in flight at once (about 60 a
/// second), of only the area asked for (`cover(_:)`), not a stream: a
/// stream lights macOS's screen-recording indicator in the menu bar for
/// every drag, and screenshots don't. If screenshots keep failing, it falls
/// back to a stream (as does `CU_LIVE_STREAM=1`, for comparing the two).
///
/// Each frame comes as a texture for `onFrame`, on the main thread, until
/// `stop()` (or this is let go). Captures are shared per screen and
/// outlast their last user briefly (paused): the next wobble of the same
/// window (grabbed again, say) has frames at once.
/// Used from the main thread only.
final class LiveBackdrop {
    private let windowID: CGWindowID
    private let colorSpaceName: CFString?
    /// A frame's texture, the rect it spans and the frame of its screen
    /// (screen coordinates).
    private let onFrame: (MTLTexture, CGRect, CGRect) -> Void
    private var sources: [Source] = []
    private var stopped = false
    /// Every capture running (or lingering), whoever uses it.
    private static var running: [Source] = []
    /// How long a capture outlives its last user.
    private static let linger: TimeInterval = 1.5

    init(windowID: CGWindowID, colorSpace: CGColorSpace?,
         onFrame: @escaping (_ texture: MTLTexture, _ spans: CGRect, _ screen: CGRect) -> Void) {
        self.windowID = windowID
        colorSpaceName = colorSpace?.name
        self.onFrame = onFrame
    }

    deinit {
        let id = ObjectIdentifier(self)
        for source in sources { Self.release(source, by: id) }
    }

    /// Captures `rect` (screen coordinates) on every screen it reaches, from
    /// now on, as well as what was asked before.
    func cover(_ rect: CGRect) {
        guard !stopped else { return }
        for screen in NSScreen.screens where screen.frame.intersects(rect) {
            let area = rect.intersection(screen.frame)
            if let source = sources.first(where: { $0.screen == screen.frame }) {
                source.want(area)
                continue
            }
            let source = Self.running.first {
                $0.screen == screen.frame && $0.windowID == windowID && $0.colorSpaceName == colorSpaceName
                    && !$0.isStopped
            } ?? {
                let made = Source(screen: screen, windowID: windowID, colorSpaceName: colorSpaceName)
                Self.running.append(made)
                made.start()
                return made
            }()
            sources.append(source)
            if source.subscribers.isEmpty { source.wanted = nil }
            source.want(area)
            source.subscribers[ObjectIdentifier(self)] = { [weak self] texture, spans in
                guard let self, !self.stopped else { return }
                self.onFrame(texture, spans, screen.frame)
            }
            // Running already: its latest frame now, not a frame from now.
            if let latest = source.latest { onFrame(latest.texture, latest.spans, screen.frame) }
        }
    }

    func stop() {
        stopped = true
        let id = ObjectIdentifier(self)
        for source in sources { Self.release(source, by: id) }
        sources = []
    }

    private static func release(_ source: Source, by id: ObjectIdentifier) {
        source.subscribers[id] = nil
        guard source.subscribers.isEmpty else { return }
        // Nothing to capture till someone asks again.
        source.wanted = nil
        DispatchQueue.main.asyncAfter(deadline: .now() + linger) {
            guard source.subscribers.isEmpty else { return }
            source.stop()
            running.removeAll { $0 === source }
        }
    }

    /// One screen's frames: screenshots, or a stream.
    private final class Source: NSObject, SCStreamOutput, @unchecked Sendable {
        let screen: CGRect
        private let displayID: CGDirectDisplayID?
        private let scale: CGFloat
        let windowID: CGWindowID
        let colorSpaceName: CFString?
        /// Who gets its frames (main thread).
        var subscribers: [ObjectIdentifier: (MTLTexture, CGRect) -> Void] = [:]
        /// What to capture (screen coordinates; main thread): all asked
        /// for since it was last idle. Nil: nothing, for now.
        var wanted: CGRect?
        /// Its last frame and what it spans (main thread).
        private(set) var latest: (texture: MTLTexture, spans: CGRect)?
        var isStopped: Bool { stopped }
        private var stopped = false
        private var stream: SCStream?
        private let queue = DispatchQueue(label: "LiveBackdrop", qos: .userInteractive)
        private var cache: CVMetalTextureCache?
        /// The last few frames: the GPU may still be reading one.
        private var recent: [CVMetalTexture] = []
        /// Screenshots asked for and shown, in order (main thread): one
        /// that comes back after a later one is dropped.
        private var asked = 0
        private var shown = 0
        private var failures = 0

        /// Screenshots in flight at once: one at a time manages ~40 a
        /// second; three keep up with the display.
        private static let inFlight = 3
        /// Failed in a row: then it streams instead.
        private static let maxFailures = 5
        private static let forceStream = ProcessInfo.processInfo.environment["CU_LIVE_STREAM"] == "1"

        init(screen: NSScreen, windowID: CGWindowID, colorSpaceName: CFString?) {
            self.screen = screen.frame
            displayID = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID
            scale = screen.backingScaleFactor
            self.windowID = windowID
            self.colorSpaceName = colorSpaceName
            super.init()
            if let device = MetalContext.device {
                CVMetalTextureCacheCreate(nil, nil, device, nil, &cache)
            }
        }

        func want(_ area: CGRect) {
            wanted = wanted?.union(area) ?? area
        }

        func start() {
            Task { [self] in
                // Usually fetched already (for the capture the wobble
                // started from): saves most of the start-up.
                guard let content = await WindowCapture.shared.recentContent(containing: windowID),
                      let display = content.displays.first(where: { $0.displayID == displayID }) else { return }
                let ownPID = ProcessInfo.processInfo.processIdentifier
                // Every app but ours (so no overlay of ours, even one made
                // later, is ever in it), without the window held.
                let apps = content.applications.filter { $0.processID != ownPID }
                let held = content.windows.filter { $0.windowID == windowID }
                let filter = SCContentFilter(display: display, including: apps, exceptingWindows: held)
                if Self.forceStream {
                    await startStream(filter)
                    return
                }
                await withTaskGroup(of: Void.self) { group in
                    for _ in 0..<Self.inFlight {
                        group.addTask { await self.takeScreenshots(filter) }
                    }
                }
                if await MainActor.run(body: { !self.stopped && self.failures >= Self.maxFailures }) {
                    NSLog("Compiz Ultron: live backdrop screenshots kept failing on screen %@; streaming instead",
                          "\(screen)")
                    await startStream(filter)
                }
            }
        }

        func stop() {
            stopped = true
            latest = nil
            recent = []
            guard let stream else { return }
            self.stream = nil
            Task { try? await stream.stopCapture() }
        }

        // MARK: Screenshots

        /// One of the loops taking screenshots of `wanted`, till stopped (or
        /// screenshots keep failing).
        private func takeScreenshots(_ filter: SCContentFilter) async {
            while true {
                let next = await MainActor.run { () -> (number: Int, area: CGRect)?? in
                    guard !self.stopped, self.failures < Self.maxFailures else { return .some(nil) }
                    guard let wanted = self.wanted else { return .none }
                    self.asked += 1
                    return (self.asked, wanted)
                }
                guard let next else {
                    // Idle: nothing asked for right now.
                    try? await Task.sleep(nanoseconds: 10_000_000)
                    continue
                }
                guard let (number, area) = next else { return }
                // Whole points, from the screen's top-left.
                let local = CGRect(x: area.minX - screen.minX, y: screen.maxY - area.maxY,
                                   width: area.width, height: area.height).integral
                    .intersection(CGRect(origin: .zero, size: screen.size))
                guard !local.isEmpty else { continue }
                let spans = CGRect(x: screen.minX + local.minX, y: screen.maxY - local.maxY,
                                   width: local.width, height: local.height)
                let config = SCStreamConfiguration()
                config.sourceRect = local
                config.width = Int((local.width * scale).rounded())
                config.height = Int((local.height * scale).rounded())
                config.pixelFormat = kCVPixelFormatType_32BGRA
                config.showsCursor = false
                if let colorSpaceName { config.colorSpaceName = colorSpaceName }
                let sample = try? await SCScreenshotManager.captureSampleBuffer(contentFilter: filter,
                                                                                  configuration: config)
                guard let sample, let pixels = CMSampleBufferGetImageBuffer(sample),
                      let made = texture(pixels) else {
                    await MainActor.run { self.failures += 1 }
                    continue
                }
                await MainActor.run {
                    self.failures = 0
                    guard number > self.shown else { return }
                    self.shown = number
                    self.show(made, spans: spans)
                }
            }
        }

        // MARK: Stream

        /// The whole screen, streamed: lights the recording indicator.
        private func startStream(_ filter: SCContentFilter) async {
            let config = SCStreamConfiguration()
            config.width = Int((screen.width * scale).rounded())
            config.height = Int((screen.height * scale).rounded())
            config.pixelFormat = kCVPixelFormatType_32BGRA
            config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
            config.queueDepth = 6
            config.showsCursor = false
            if let colorSpaceName { config.colorSpaceName = colorSpaceName }
            let stream = SCStream(filter: filter, configuration: config, delegate: nil)
            guard (try? stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)) != nil else { return }
            let go = await MainActor.run { () -> Bool in
                guard !self.stopped else { return false }
                self.stream = stream
                return true
            }
            guard go else { return }
            // Stopped while starting: stop again once it's running.
            defer { if stopped { Task { try? await stream.stopCapture() } } }
            do {
                try await stream.startCapture()
            } catch {
                NSLog("Compiz Ultron: live backdrop failed for screen %@: %@", "\(screen)", "\(error)")
                // Not to be shared: the next wobble starts its own.
                await MainActor.run { self.stopped = true }
            }
        }

        func stream(_ stream: SCStream, didOutputSampleBuffer sampleBuffer: CMSampleBuffer, of type: SCStreamOutputType) {
            guard type == .screen,
                  let attachments = CMSampleBufferGetSampleAttachmentsArray(sampleBuffer, createIfNecessary: false)
                      as? [[SCStreamFrameInfo: Any]],
                  let raw = attachments.first?[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
                  let pixels = CMSampleBufferGetImageBuffer(sampleBuffer),
                  let made = texture(pixels) else { return }
            let spans = screen
            DispatchQueue.main.async { [self] in
                show(made, spans: spans)
            }
        }

        // MARK: Frames

        private func texture(_ pixels: CVPixelBuffer) -> CVMetalTexture? {
            guard let cache else { return nil }
            var made: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(nil, cache, pixels, nil, .bgra8Unorm,
                                                      CVPixelBufferGetWidth(pixels), CVPixelBufferGetHeight(pixels),
                                                      0, &made)
            return made
        }

        /// Main thread.
        private func show(_ made: CVMetalTexture, spans: CGRect) {
            guard !stopped, let texture = CVMetalTextureGetTexture(made) else { return }
            recent = Array((recent + [made]).suffix(Self.inFlight + 1))
            latest = (texture, spans)
            for deliver in subscribers.values { deliver(texture, spans) }
        }
    }
}
