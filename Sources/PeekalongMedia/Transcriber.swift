import AVFoundation
import PeekalongCore
import Speech

/// Turns a recording's sound into timed words, entirely on this Mac.
public enum Transcriber {
    public enum Failure: LocalizedError {
        case noSound, noWords, unsupported(String), denied
        public var errorDescription: String? {
            switch self {
            case .noSound: "This recording has no sound. Turn on Microphone or Mac audio before recording."
            case .noWords: "No speech was found in this recording."
            case .unsupported(let language): "This Mac can't transcribe \(language) without the internet. Choose another language."
            case .denied: "Speech recognition is off. Turn it on for Peekalong in System Settings, under Privacy & Security."
            }
        }
    }

    /// Languages this Mac can transcribe on its own.
    public static func languages() async -> [Locale] {
        var found: [Locale] = []
        #if compiler(>=6.2)
        if #available(macOS 26, *), SpeechTranscriber.isAvailable { found = await SpeechTranscriber.supportedLocales }
        #endif
        if found.isEmpty { found = SFSpeechRecognizer.supportedLocales().filter { SFSpeechRecognizer(locale: $0)?.supportsOnDeviceRecognition == true } }
        return found.sorted { name($0) < name($1) }
    }

    public static func name(_ l: Locale) -> String { Locale.current.localizedString(forIdentifier: l.identifier) ?? l.identifier }

    public static func captions(for recording: Recording, language: Locale = .current,
                                progress: @escaping @Sendable (Double) -> Void = { _ in }) async throws -> [Caption] {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Peekalong-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let asset = AVURLAsset(url: recording.movie), tracks = try await asset.loadTracks(withMediaType: .audio)
        guard !tracks.isEmpty else { throw Failure.noSound }
        // The microphone is recorded last. Prefer it, then try everything together.
        let choices: [[AVAssetTrack]] = tracks.count > 1 ? [[tracks[tracks.count - 1]], tracks] : [tracks]
        for (i, choice) in choices.enumerated() {
            let file = folder.appendingPathComponent("sound-\(i).wav")
            try await extract(choice, of: asset, to: file)
            let words = try await transcribe(file, language: language, duration: recording.duration, progress: progress)
            if !words.isEmpty { return Caption.lines(from: words) }
        }
        throw Failure.noWords
    }

    private static func transcribe(_ file: URL, language: Locale, duration: Double, progress: @escaping @Sendable (Double) -> Void) async throws -> [Word] {
        #if compiler(>=6.2)
        if #available(macOS 26, *), SpeechTranscriber.isAvailable {
            guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: language) else { throw Failure.unsupported(name(language)) }
            let transcriber = SpeechTranscriber(locale: locale, transcriptionOptions: [], reportingOptions: [], attributeOptions: [.audioTimeRange])
            // Apple's language model, fetched by macOS the first time. The sound itself never leaves the Mac.
            if let request = try await AssetInventory.assetInstallationRequest(supporting: [transcriber]) { try await request.downloadAndInstall() }
            let analyzer = SpeechAnalyzer(modules: [transcriber])
            let reading = Task {
                var words: [Word] = []
                for try await result in transcriber.results {
                    for run in result.text.runs {
                        guard let range = run.audioTimeRange else { continue }
                        add(String(result.text[run.range].characters), from: range.start.seconds, to: range.end.seconds, to: &words)
                    }
                    progress(min(1, (words.last?.end ?? 0) / max(duration, 0.1)))
                }
                return words
            }
            do {
                if let end = try await analyzer.analyzeSequence(from: AVAudioFile(forReading: file)) { try await analyzer.finalizeAndFinish(through: end) }
                else { await analyzer.cancelAndFinishNow() }
            } catch {
                reading.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }
            return try await reading.value
        }
        #endif
        return try await transcribeOlder(file, language: language, duration: duration, progress: progress)
    }

    private static func add(_ text: String, from start: Double, to end: Double, to words: inout [Word]) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        // Punctuation can arrive on its own; it belongs to the word before.
        if t.allSatisfy(\.isPunctuation), !words.isEmpty { words[words.count - 1].text += t } else { words.append(Word(t, start: start, end: end)) }
    }

    /// macOS 14 and 15. That recogniser is unreliable on long files, so it gets short pieces.
    private static func transcribeOlder(_ file: URL, language: Locale, duration: Double, progress: @escaping @Sendable (Double) -> Void) async throws -> [Word] {
        guard let recognizer = SFSpeechRecognizer(locale: language), recognizer.supportsOnDeviceRecognition else { throw Failure.unsupported(name(language)) }
        let status = await withCheckedContinuation { c in SFSpeechRecognizer.requestAuthorization { c.resume(returning: $0) } }
        guard status == .authorized else { throw Failure.denied }
        let audio = try AVAudioFile(forReading: file), rate = audio.processingFormat.sampleRate, piece = 40.0
        var words: [Word] = [], offset = 0.0
        while audio.framePosition < audio.length {
            try Task.checkCancellation()
            guard let buffer = AVAudioPCMBuffer(pcmFormat: audio.processingFormat, frameCapacity: AVAudioFrameCount(piece * rate)) else { break }
            try audio.read(into: buffer)
            if buffer.frameLength == 0 { break }
            let request = SFSpeechAudioBufferRecognitionRequest()
            request.requiresOnDeviceRecognition = true
            request.shouldReportPartialResults = false
            request.addsPunctuation = true
            request.append(buffer)
            request.endAudio()
            let once = Once()
            let found: [Word] = await withCheckedContinuation { c in
                recognizer.recognitionTask(with: request) { result, error in
                    if let result, result.isFinal {
                        let segments = result.bestTranscription.segments.map { Word($0.substring, start: $0.timestamp, end: $0.timestamp + $0.duration) }
                        if once.first() { c.resume(returning: segments) }
                    } else if error != nil, once.first() { c.resume(returning: []) } // silence is reported as an error
                }
            }
            words += found.map { Word($0.text, start: $0.start + offset, end: $0.end + offset) }
            offset += Double(buffer.frameLength) / rate
            progress(min(1, offset / max(duration, 0.1)))
        }
        return words
    }

    private final class Once: @unchecked Sendable {
        private let lock = NSLock()
        private var used = false
        func first() -> Bool { lock.withLock { defer { used = true }; return !used } }
    }

    /// Writes mono speech-quality sound, with silence wherever the track has gaps, so times still match the video.
    private static func extract(_ tracks: [AVAssetTrack], of asset: AVAsset, to file: URL) async throws {
        let rate = 16_000.0, reader = try AVAssetReader(asset: asset)
        let settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate, AVNumberOfChannelsKey: 1,
                                       AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false, AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false]
        let output = AVAssetReaderAudioMixOutput(audioTracks: tracks, audioSettings: settings)
        reader.add(output)
        guard reader.startReading() else { throw reader.error ?? CocoaError(.fileReadUnknown) }
        let out = try AVAudioFile(forWriting: file, settings: settings, commonFormat: .pcmFormatInt16, interleaved: true)
        func write(_ n: Int, _ fill: (UnsafeMutablePointer<Int16>) throws -> Void) throws {
            guard n > 0, let buffer = AVAudioPCMBuffer(pcmFormat: out.processingFormat, frameCapacity: AVAudioFrameCount(n)) else { return }
            buffer.frameLength = AVAudioFrameCount(n)
            try fill(buffer.int16ChannelData![0])
            try out.write(from: buffer)
        }
        var position = 0
        while let sample = output.copyNextSampleBuffer() {
            try Task.checkCancellation()
            let begins = Int((sample.presentationTimeStamp.seconds * rate).rounded()), n = sample.numSamples
            while begins - position > 160 {
                let silence = min(begins - position, 160_000)
                try write(silence) { $0.update(repeating: 0, count: silence) }
                position += silence
            }
            guard let data = sample.dataBuffer else { continue }
            try write(n) { CMBlockBufferCopyDataBytes(data, atOffset: 0, dataLength: n * 2, destination: $0) }
            position += n
        }
        if reader.status == .failed { throw reader.error ?? CocoaError(.fileReadUnknown) }
    }
}
