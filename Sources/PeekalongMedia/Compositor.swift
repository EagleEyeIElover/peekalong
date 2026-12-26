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

    init(timeRange: CMTimeRange, track: CMPersistentTrackID, scene: Scene, layout: Layout) {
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
                Self.renderer.render(source, at: request.compositionTime.seconds, scene: instruction.scene,
                                     layout: instruction.layout, to: output)
                request.finish(withComposedVideoFrame: output)
            }
        }
    }
}

extension Recording {
    /// The finished picture as a composition over `track`, for a player or a reader.
    public func composition(track: CMPersistentTrackID, shortSide: CGFloat, fps: Int32 = 60) -> AVVideoComposition {
        let layout = Layout(source: size, frame: project.style.frame, shortSide: shortSide)
        let c = AVMutableVideoComposition()
        c.customVideoCompositorClass = Compositor.self
        c.renderSize = layout.canvas
        c.frameDuration = CMTime(value: 1, timescale: fps)
        c.sourceTrackIDForFrameTiming = kCMPersistentTrackID_Invalid
        c.colorPrimaries = AVVideoColorPrimaries_ITU_R_709_2
        c.colorTransferFunction = AVVideoTransferFunction_ITU_R_709_2
        c.colorYCbCrMatrix = AVVideoYCbCrMatrix_ITU_R_709_2
        c.instructions = [SceneInstruction(timeRange: CMTimeRange(start: .zero, duration: CMTime(seconds: duration + 10, preferredTimescale: 600)),
                                           track: track, scene: scene, layout: layout)]
        return c
    }
}
