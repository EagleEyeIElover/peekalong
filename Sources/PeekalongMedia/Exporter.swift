import AVFoundation
import PeekalongCore

public enum ExportSize: String, CaseIterable, Sendable {
    case hd, full
    public var shortSide: CGFloat { self == .hd ? 1080 : .greatestFiniteMagnitude }
}

public enum Exporter {
    /// Writes an MP4. The file appears at `destination` only once it is complete.
    public static func export(_ recording: Recording, to destination: URL, size: ExportSize = .hd, fps: Int32 = 60,
                              progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws {
        let trim = recording.trim
        guard trim.duration > 0 else { throw CocoaError(.fileWriteUnknown) }
        let asset = AVURLAsset(url: recording.movie, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw Recording.LoadError.noVideo }
        let audio = try await asset.loadTracks(withMediaType: .audio)
        let composition = recording.composition(track: track.trackID, shortSide: size.shortSide, fps: fps)

        let reader = try AVAssetReader(asset: asset)
        let start = CMTime(seconds: trim.start, preferredTimescale: 60_000)
        reader.timeRange = CMTimeRange(start: start, duration: CMTime(seconds: trim.duration, preferredTimescale: 60_000))
        let frames = AVAssetReaderVideoCompositionOutput(videoTracks: [track], videoSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
        ])
        frames.videoComposition = composition
        frames.alwaysCopiesSampleData = false
        reader.add(frames)

        let temporary = try FileManager.default.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: destination, create: true)
        defer { try? FileManager.default.removeItem(at: temporary) }
        let partial = temporary.appendingPathComponent("export.mp4")
        let writer = try AVAssetWriter(outputURL: partial, fileType: .mp4)
        writer.shouldOptimizeForNetworkUse = true
        let canvas = composition.renderSize, pixels = canvas.width * canvas.height
        let video = AVAssetWriterInput(mediaType: .video, outputSettings: [
            // H.264 plays everywhere but its hardware encoder stops at 4096 pixels.
            AVVideoCodecKey: max(canvas.width, canvas.height) > 4096 ? AVVideoCodecType.hevc : .h264,
            AVVideoWidthKey: canvas.width, AVVideoHeightKey: canvas.height,
            AVVideoCompressionPropertiesKey: [
                AVVideoAverageBitRateKey: Int(pixels * CGFloat(fps) * 0.11), AVVideoExpectedSourceFrameRateKey: fps,
            ],
            AVVideoColorPropertiesKey: colorProperties,
        ])
        writer.add(video)
        var pairs: [(AVAssetReaderOutput, AVAssetWriterInput)] = [(frames, video)]
        if !audio.isEmpty {
            let mix = AVAssetReaderAudioMixOutput(audioTracks: audio, audioSettings: nil)
            reader.add(mix)
            let input = AVAssetWriterInput(mediaType: .audio, outputSettings: aac(channels: 2))
            writer.add(input)
            pairs.append((mix, input))
        }

        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        guard writer.startWriting() else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        writer.startSession(atSourceTime: start)

        let pumps = pairs.enumerated().map { index, pair in
            Pump(output: pair.0, input: pair.1,
                 report: index == 0 ? { progress(min(1, ($0 - trim.start) / trim.duration)) } : nil)
        }
        // If one side fails the other would wait for it forever, so stop them together.
        for pump in pumps { pump.onFailure = { [weak pump] in for other in pumps where other !== pump { other.stop() } } }
        await withTaskCancellationHandler {
            await withTaskGroup(of: Void.self) { group in
                for pump in pumps { group.addTask { await pump.run() } }
            }
        } onCancel: { pumps.forEach { $0.stop() } }
        pumps.forEach { $0.onFailure = nil }

        // Only close the reader once nothing is reading from it; doing it earlier crashes AVFoundation.
        guard !Task.isCancelled, reader.status == .completed, writer.status == .writing else {
            let error = reader.error ?? writer.error
            reader.cancelReading()
            writer.cancelWriting()
            if Task.isCancelled { throw CancellationError() }
            throw error ?? CocoaError(.fileReadUnknown)
        }
        await writer.finishWriting()
        guard writer.status == .completed else { throw writer.error ?? CocoaError(.fileWriteUnknown) }
        if FileManager.default.fileExists(atPath: destination.path) {
            _ = try FileManager.default.replaceItemAt(destination, withItemAt: partial)
        } else {
            try FileManager.default.moveItem(at: partial, to: destination)
        }
    }
}

let colorProperties = [
    AVVideoColorPrimariesKey: AVVideoColorPrimaries_ITU_R_709_2,
    AVVideoTransferFunctionKey: AVVideoTransferFunction_ITU_R_709_2,
    AVVideoYCbCrMatrixKey: AVVideoYCbCrMatrix_ITU_R_709_2,
]

func aac(channels: Int) -> [String: Any] {
    [AVFormatIDKey: kAudioFormatMPEG4AAC, AVSampleRateKey: 48_000, AVNumberOfChannelsKey: channels, AVEncoderBitRateKey: 96_000 * channels]
}

/// Moves samples from a reader output to a writer input until either side ends. Everything runs on its own queue.
private final class Pump: @unchecked Sendable {
    let output: AVAssetReaderOutput, input: AVAssetWriterInput, report: ((Double) -> Void)?
    var onFailure: (() -> Void)?
    private let queue = DispatchQueue(label: "peekalong.export")
    private var continuation: CheckedContinuation<Void, Never>?
    private var done = false

    init(output: AVAssetReaderOutput, input: AVAssetWriterInput, report: ((Double) -> Void)?) {
        self.output = output
        self.input = input
        self.report = report
    }

    func run() async {
        await withCheckedContinuation { c in
            queue.async { [self] in
                if done { return c.resume() } // stopped before it began
                continuation = c
                input.requestMediaDataWhenReady(on: queue) { [self] in
                    while !done, input.isReadyForMoreMediaData {
                        autoreleasepool {
                            guard let sample = output.copyNextSampleBuffer() else { return finish() }
                            report?(sample.presentationTimeStamp.seconds)
                            if !input.append(sample) { finish(); onFailure?() }
                        }
                    }
                }
            }
        }
    }

    func stop() { queue.async { self.finish() } }

    private func finish() {
        guard !done else { return }
        done = true
        input.markAsFinished()
        continuation?.resume()
        continuation = nil
    }
}
