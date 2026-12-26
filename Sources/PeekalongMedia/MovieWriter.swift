import AVFoundation
import PeekalongCore

/// Writes the raw movie. Not thread safe: call everything on one queue.
final class MovieWriter {
    private let writer: AVAssetWriter
    private let video: AVAssetWriterInput
    private let system: AVAssetWriterInput?
    private let mic: AVAssetWriterInput?
    private let adaptor: AVAssetWriterInputPixelBufferAdaptor
    private var last: (buffer: CVPixelBuffer, time: CMTime)?
    private(set) var origin: CMTime?

    init(url: URL, width: Int, height: Int, systemAudio: Bool, microphone: Bool) throws {
        writer = try AVAssetWriter(outputURL: url, fileType: .mov)
        writer.movieFragmentInterval = CMTime(seconds: 5, preferredTimescale: 600) // readable after a crash
        video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            AVVideoCodecKey: AVVideoCodecType.hevc, AVVideoWidthKey: width, AVVideoHeightKey: height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: min(60_000_000, max(8_000_000, width * height * 7)),
                AVVideoExpectedSourceFrameRateKey: 60, AVVideoMaxKeyFrameIntervalDurationKey: 1,
                AVVideoAllowFrameReorderingKey: false,
            ],
            AVVideoColorPropertiesKey: colorProperties,
        ])
        adaptor = AVAssetWriterInputPixelBufferAdaptor(assetWriterInput: video, sourcePixelBufferAttributes: nil)
        system = systemAudio ? AVAssetWriterInput(mediaType: .audio, outputSettings: aac(channels: 2)) : nil
        mic = microphone ? AVAssetWriterInput(mediaType: .audio, outputSettings: aac(channels: 1)) : nil
        for input in [video, system, mic].compactMap({ $0 }) {
            input.expectsMediaDataInRealTime = true
            writer.add(input)
        }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }

    var error: Error? { writer.status == .failed ? writer.error ?? CocoaError(.fileWriteUnknown) : nil }

    /// Returns true for the first frame, which defines time zero.
    @discardableResult
    func append(_ buffer: CVPixelBuffer, at time: CMTime) -> Bool {
        guard writer.status == .writing else { return false }
        var time = time
        let isFirst = origin == nil
        if isFirst { origin = time; writer.startSession(atSourceTime: time) }
        if let last, time <= last.time { time = last.time + CMTime(value: 1, timescale: 1000) }
        // On overload keep the image anyway, so the next repeat shows it.
        guard video.isReadyForMoreMediaData else { last = (buffer, last?.time ?? time); return isFirst }
        if adaptor.append(buffer, withPresentationTime: time) { last = (buffer, time) }
        return isFirst
    }

    /// A still screen sends no frames. Repeating the last one keeps audio interleaving and crash recovery working.
    func repeatFrame(ifOlderThan age: Double, now: CMTime) {
        guard let last, (now - last.time).seconds > age else { return }
        append(last.buffer, at: now - CMTime(value: 1, timescale: 10))
    }

    enum Source { case system, microphone }

    func append(_ sample: CMSampleBuffer, from source: Source) {
        guard writer.status == .writing, let origin, sample.presentationTimeStamp >= origin,
              let input = source == .system ? system : mic, input.isReadyForMoreMediaData else { return }
        input.append(sample)
    }

    func finish(at end: CMTime) async throws {
        guard let last, let origin, writer.status == .writing else {
            let error = writer.error
            writer.cancelWriting()
            throw error ?? CaptureError.noFrames
        }
        for _ in 0..<50 where !video.isReadyForMoreMediaData { try? await Task.sleep(for: .milliseconds(10)) }
        let end = max(end, last.time + CMTime(value: 1, timescale: 60), origin + CMTime(value: 1, timescale: 30))
        append(last.buffer, at: end - CMTime(value: 1, timescale: 60))
        writer.endSession(atSourceTime: end)
        [video, system, mic].forEach { $0?.markAsFinished() }
        await writer.finishWriting()
        if writer.status != .completed { throw writer.error ?? CocoaError(.fileWriteUnknown) }
    }
}

public enum CaptureError: LocalizedError {
    case noFrames, sourceGone, noMicrophone
    public var errorDescription: String? {
        switch self {
        case .noFrames: "The screen sent no picture, so there is nothing to save."
        case .sourceGone: "That screen or window is no longer available."
        case .noMicrophone: "No microphone is available."
        }
    }
}
