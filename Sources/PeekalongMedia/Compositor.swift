import AVFoundation
import PeekalongCore

final class SceneInstruction: NSObject, AVVideoCompositionInstructionProtocol, @unchecked Sendable {
    let timeRange: CMTimeRange
    let enablePostProcessing = false
    let containsTweening = true
    let requiredSourceTrackIDs: [NSValue]?
    let passthroughTrackID = kCMPersistentTrackID_Invalid
    let track: CMPersistentTrackID
    let scene: Scene
    let layout: Layout
    /// `nil` when playing the original recording directly.
    let map: TimeMap?

    init(timeRange: CMTimeRange, track: CMPersistentTrackID, scene: Scene, layout: Layout, map: TimeMap?) {
        self.map = map
        self.timeRange = timeRange
        self.track = track
        self.scene = scene
        self.layout = layout
        requiredSourceTrackIDs = [NSNumber(value: track)]
    }
}

final class Compositor: NSObject, AVVideoCompositing, @unchecked Sendable {
    private static let renderer = FrameRenderer()
    private let queue = DispatchQueue(label: "peekalong.compositor", qos: .userInteractive)

    let sourcePixelBufferAttributes: [String: any Sendable]? = [
        kCVPixelBufferPixelFormatTypeKey as String: [kCVPixelFormatType_32BGRA],
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]
    let requiredPixelBufferAttributesForRenderContext: [String: any Sendable] = [
        kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        kCVPixelBufferMetalCompatibilityKey as String: true,
    ]

    func renderContextChanged(_ newRenderContext: AVVideoCompositionRenderContext) {}

    func startRequest(_ request: AVAsynchronousVideoCompositionRequest) {
        queue.async {
            autoreleasepool {
                guard let instruction = request.videoCompositionInstruction as? SceneInstruction,
                      let source = request.sourceFrame(byTrackID: instruction.track),
                      let output = request.renderContext.newPixelBuffer() else {
                    return request.finish(with: CocoaError(.fileReadCorruptFile))
                }
                let t = request.compositionTime.seconds
                Self.renderer.render(source, at: instruction.map?.source(at: t) ?? t, scene: instruction.scene,
                                     layout: instruction.layout, to: output)
                request.finish(withComposedVideoFrame: output)
            }
        }
    }
}

extension Recording {
    /// The finished picture as a composition over `track`, for a player or a reader.
    public func composition(track: CMPersistentTrackID, shortSide: CGFloat, fps: Int32 = 60, map: TimeMap? = nil) -> AVVideoComposition {
        let layout = Layout(source: size, frame: project.style.frame, shortSide: shortSide)
        let c = AVMutableVideoComposition()
        c.customVideoCompositorClass = Compositor.self
        c.renderSize = layout.canvas
        c.frameDuration = CMTime(value: 1, timescale: fps)
        c.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
        c.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        c.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        c.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        c.instructions = [SceneInstruction(timeRange: CMTimeRange(start: .zero, duration: CMTime(seconds: max(duration, map?.duration ?? 0) + 10, preferredTimescale: 600)),
                                           track: track, scene: scene, layout: layout, map: map)]
        return c
    }

    /// The size of the finished video.
    public func canvas(shortSide: CGFloat) -> CGSize { Layout(source: size, frame: project.style.frame, shortSide: shortSide).canvas }

    /// Turns a spot on the finished picture into a spot on the recording. Both are 0...1 from the top left.
    public func locate(_ p: V2, at t: Double) -> V2? {
        let l = Layout(source: size, frame: project.style.frame, shortSide: 1000), v = scene.camera.viewport(at: t)
        let q = V2((p.x * l.canvas.width - l.content.minX) / l.content.width, (p.y * l.canvas.height - l.content.minY) / l.content.height)
        guard q.x >= 0, q.y >= 0, q.x <= 1, q.y <= 1 else { return nil }
        return v.origin + q * v.size
    }

    /// The clips laid end to end, ready to play or export.
    public func timeline() async throws -> Timeline {
        let asset = AVURLAsset(url: movie, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let source = try await asset.loadTracks(withMediaType: .video).first else { throw LoadError.noVideo }
        let result = AVMutableComposition()
        guard let video = result.addMutableTrack(withMediaType: .video, preferredTrackID: kCMPersistentTrackID_Invalid) else { throw LoadError.noVideo }
        var sounds: [(from: AVAssetTrack, range: CMTimeRange, to: AVMutableCompositionTrack)] = []
        for track in try await asset.loadTracks(withMediaType: .audio) {
            if let to = result.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) {
                sounds.append((track, try await track.load(.timeRange), to))
            }
        }
        func time(_ s: Double) -> CMTime { CMTime(seconds: s, preferredTimescale: 60_000) }
        let clips = clips
        var at = CMTime.zero
        for clip in clips {
            let range = CMTimeRange(start: time(clip.start), end: time(clip.end))
            try video.insertTimeRange(range, of: source, at: at)
            for sound in sounds where !clip.isMuted {
                // Sound can start late or stop early, and only what exists can be inserted.
                let part = range.intersection(sound.range)
                if part.duration > .zero { try sound.to.insertTimeRange(part, of: sound.from, at: at + (part.start - range.start)) }
            }
            var length = range.duration
            if clip.speed != 1 {
                length = CMTimeMultiplyByFloat64(range.duration, multiplier: 1 / clip.speed)
                result.scaleTimeRange(CMTimeRange(start: at, duration: range.duration), toDuration: length)
            }
            at = at + length
        }
        return Timeline(asset: result, videoTrack: video.trackID, map: TimeMap(clips))
    }
}

public struct Timeline: @unchecked Sendable {
    /// Not changed after it is built.
    public let asset: AVComposition
    public let videoTrack: CMPersistentTrackID
    public let map: TimeMap
}
