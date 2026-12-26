import AVFoundation
import PeekalongCore
import ScreenCaptureKit

public struct CaptureOptions: Sendable {
    public enum Source: Hashable, Sendable { case display(CGDirectDisplayID), window(CGWindowID) }
    public var source: Source
    public var strength: ZoomStrength
    public var style: Style
    public var systemAudio: Bool
    public var microphone: Bool
    /// Whether to record the menu bar and Dock. Only matters for a whole display.
    public var showsBars: Bool

    public init(source: Source, strength: ZoomStrength = .medium, style: Style = Style(), systemAudio: Bool = false, microphone: Bool = false, showsBars: Bool = true) {
        self.source = source
        self.strength = strength
        self.style = style
        self.systemAudio = systemAudio
        self.microphone = microphone
        self.showsBars = showsBars
    }
}

/// Records one session into a recording folder. Capture callbacks all run on `queue`.
public final class CaptureEngine: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    public let folder: URL
    /// Called if capture ends by itself, for example when the window closes. Call `stop()` to save what there is.
    public var onInterrupted: (@Sendable () -> Void)?

    private let options: CaptureOptions
    private let queue = DispatchQueue(label: "peekalong.capture", qos: .userInteractive)
    private var stream: SCStream?
    private var mic: AVCaptureSession?
    private var writer: MovieWriter?
    private var events: EventRecorder?
    private var heartbeat: DispatchSourceTimer?
    private var outputSize = CGSize.zero
    private var stopping: Task<Void, Error>?

    public init(options: CaptureOptions, library: URL = Recording.library) {
        self.options = options
        let name = DateFormatter()
        name.locale = Locale(identifier: "en_US_POSIX")
        name.dateFormat = "yyyy-MM-dd HH.mm.ss"
        folder = library.appendingPathComponent(name.string(from: Date())).appendingPathExtension(Recording.pathExtension)
    }

    @MainActor public func start() async throws {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let filter: SCContentFilter, area: EventRecorder.Area
        switch options.source {
        case .display(let id):
            guard let display = content.displays.first(where: { $0.displayID == id }) else { throw CaptureError.sourceGone }
            var hidden = content.applications.filter { $0.processID == getpid() }, kept: [SCWindow] = []
            if !options.showsBars {
                let bars = Self.barApplications(in: content)
                hidden += bars
                // The Dock app also draws the wallpaper, which has to stay.
                kept = content.windows.filter { w in w.windowLayer < 0 && bars.contains { $0.processID == w.owningApplication?.processID } }
            }
            filter = SCContentFilter(display: display, excludingApplications: hidden, exceptingWindows: kept)
            if !options.showsBars, #available(macOS 14.2, *) { filter.includeMenuBar = false }
            area = .fixed(CGDisplayBounds(id))
        case .window(let id):
            guard let window = content.windows.first(where: { $0.windowID == id }) else { throw CaptureError.sourceGone }
            filter = SCContentFilter(desktopIndependentWindow: window)
            area = .window(id)
        }

        func even(_ v: CGFloat) -> Int { max(2, Int(v / 2) * 2) }
        let scale = CGFloat(filter.pointPixelScale)
        let config = SCStreamConfiguration()
        config.width = even(filter.contentRect.width * scale)
        config.height = even(filter.contentRect.height * scale)
        config.captureResolution = .best
        config.minimumFrameInterval = CMTime(value: 1, timescale: 60)
        config.queueDepth = 8
        config.pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        config.colorSpaceName = CGColorSpace.itur_709
        config.colorMatrix = CGDisplayStream.yCbCrMatrix_ITU_R_709_2
        config.showsCursor = false // drawn later, so it can be smoothed
        config.ignoreShadowsSingleWindow = true
        config.capturesAudio = options.systemAudio
        config.excludesCurrentProcessAudio = true
        config.sampleRate = 48_000
        config.channelCount = 2
        outputSize = CGSize(width: config.width, height: config.height)

        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            try Recording.write(Project(strength: options.strength, style: options.style), to: folder)
            writer = try MovieWriter(url: Recording.movie(in: folder), width: config.width, height: config.height,
                                     systemAudio: options.systemAudio, microphone: options.microphone)
            events = try EventRecorder(url: Recording.events(in: folder), area: area)
            if options.microphone { mic = try startMicrophone() }
            let stream = SCStream(filter: filter, configuration: config, delegate: self)
            try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: queue)
            if options.systemAudio { try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue) }
            self.stream = stream
            events?.start()
            try await stream.startCapture()
        } catch {
            events?.stop()
            mic?.stopRunning()
            stream = nil
            try? FileManager.default.removeItem(at: folder)
            throw error
        }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 0.5, repeating: 0.25)
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            writer?.repeatFrame(ifOlderThan: 0.5, now: CMClockGetTime(CMClockGetHostTimeClock()))
            if writer?.error != nil { heartbeat?.cancel(); onInterrupted?() }
        }
        timer.resume()
        heartbeat = timer
    }

    /// The Dock, the system's menu bar items, and apps that live only in the menu bar.
    private static func barApplications(in content: SCShareableContent) -> [SCRunningApplication] {
        let system: Set = ["com.apple.dock", "com.apple.controlcenter", "com.apple.systemuiserver"]
        return content.applications.filter { app in
            if system.contains(app.bundleIdentifier) { return true }
            let windows = content.windows.filter { $0.owningApplication?.processID == app.processID && $0.isOnScreen }
            let inBar = windows.contains { $0.windowLayer == Int(CGWindowLevelForKey(.statusWindow)) && $0.frame.height <= 100 }
            return inBar && !windows.contains { $0.windowLayer == 0 }
        }
    }

    /// Stops and saves. Safe to call more than once; later calls wait for the first.
    @MainActor public func stop() async throws {
        if let stopping { return try await stopping.value }
        let task = Task { @MainActor in
            let end = CMClockGetTime(CMClockGetHostTimeClock())
            events?.stop()
            try? await stream?.stopCapture() // already stopped if interrupted
            mic?.stopRunning()
            let writer = await withCheckedContinuation { done in
                queue.async { [self] in
                    heartbeat?.cancel()
                    let w = self.writer
                    self.writer = nil
                    done.resume(returning: Box(w))
                }
            }
            stream = nil
            do { try await writer.value?.finish(at: end) } catch {
                if case CaptureError.noFrames = error { try? FileManager.default.removeItem(at: folder) }
                throw error
            }
        }
        stopping = task
        try await task.value
    }

    private struct Box: @unchecked Sendable { let value: MovieWriter?; init(_ v: MovieWriter?) { value = v } }

    private func startMicrophone() throws -> AVCaptureSession {
        guard let device = AVCaptureDevice.default(for: .audio) else { throw CaptureError.noMicrophone }
        let session = AVCaptureSession(), output = AVCaptureAudioDataOutput()
        let input = try AVCaptureDeviceInput(device: device)
        guard session.canAddInput(input), session.canAddOutput(output) else { throw CaptureError.noMicrophone }
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
        session.startRunning()
        return session
    }

    // MARK: Callbacks, on `queue`

    public func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard sample.isValid, let sample = Self.onHostClock(sample, from: stream.synchronizationClock) else { return }
        guard type == .screen else { writer?.append(sample, from: .system); return }
        guard let info = (CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, let status = SCFrameStatus(rawValue: raw), status == .complete || status == .started,
              let image = sample.imageBuffer else { return }
        if let value = info[.contentRect], let r = CGRect(dictionaryRepresentation: value as! CFDictionary), r.width > 0 {
            let k = info[.scaleFactor] as? CGFloat ?? 1
            func n(_ v: CGFloat, _ full: CGFloat) -> Double {
                let x = v * k / full
                return abs(x - 1) < 0.003 ? 1 : (x * 10_000).rounded() / 10_000
            }
            let content = Rect(x: n(r.minX, outputSize.width), y: n(r.minY, outputSize.height),
                               w: n(r.width, outputSize.width), h: n(r.height, outputSize.height))
            // Content can't be larger than its frame; ignore anything that says so.
            if content.x + content.w <= 1.01, content.y + content.h <= 1.01 { events?.setContent(content) }
        }
        if writer?.append(image, at: sample.presentationTimeStamp) == true {
            events?.setOrigin(sample.presentationTimeStamp.seconds)
        }
    }

    public func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        guard let sample = Self.onHostClock(sample, from: mic?.synchronizationClock) else { return }
        writer?.append(sample, from: .microphone)
    }

    public func stream(_ stream: SCStream, didStopWithError error: Error) { onInterrupted?() }

    /// Video, both audio sources and cursor events must agree on the time.
    private static func onHostClock(_ sample: CMSampleBuffer, from clock: CMClock?) -> CMSampleBuffer? {
        let host = CMClockGetHostTimeClock()
        guard let clock, clock != host else { return sample }
        let old = sample.presentationTimeStamp
        let shift = CMSyncConvertTime(old, from: clock, to: host) - old
        guard shift.isNumeric, abs(shift.seconds) > 0.0005,
              let timing = try? sample.sampleTimingInfos().map({ info -> CMSampleTimingInfo in
                  var info = info
                  info.presentationTimeStamp = info.presentationTimeStamp + shift
                  info.decodeTimeStamp = .invalid
                  return info
              }) else { return sample }
        return try? CMSampleBuffer(copying: sample, withNewTiming: timing)
    }
}
