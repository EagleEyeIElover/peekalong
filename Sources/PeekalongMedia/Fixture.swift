import AVFoundation
import PeekalongCore

/// A synthetic recording with a known layout, for tests and demos. Needs no screen permission.
public enum Fixture {
    /// Bullseyes the scripted cursor visits, as fractions of the frame.
    public static let targets = [V2(0.2, 0.25), V2(0.8, 0.7), V2(0.5, 0.5)]
    static let screen = Rect(x: 0, y: 0, w: 1600, h: 1000)

    public static func make(at folder: URL, duration: Double = 14, audio: Bool = true) async throws {
        try? FileManager.default.removeItem(at: folder)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let width = 1600, height = 1000
        let writer = try MovieWriter(url: Recording.movie(in: folder), width: width, height: height, systemAudio: audio, microphone: false)
        var picture: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA,
                            [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary, &picture)
        guard let picture else { throw CocoaError(.fileWriteUnknown) }
        paint(picture)

        // Mimic a still screen: one frame, then only heartbeats.
        let start = 1000.0
        func time(_ t: Double) -> CMTime { CMTime(seconds: start + t, preferredTimescale: 48_000) }
        writer.append(picture, at: time(0))
        for i in 1...Int(duration * 4) {
            let t = Double(i) / 4
            if audio, let tone = tone(at: time(t - 0.25), frames: 12_000) { writer.append(tone, from: .system) }
            writer.repeatFrame(ifOlderThan: 0.5, now: time(t))
            try await Task.sleep(for: .milliseconds(2))
        }
        try await writer.finish(at: time(duration))

        var events: [EventLog.Event] = [.area(start - 1, screen: screen, content: .unit), .origin(start)]
        func pixel(_ p: V2) -> V2 { V2(p.x * screen.w, p.y * screen.h) }
        // Glide between targets, clicking on each.
        let stops: [(Double, V2)] = [(0, V2(0.5, 0.9)), (2, V2(0.5, 0.9)), (3, targets[0]), (6, targets[0]), (7, targets[1]), (duration, targets[1])]
        for i in 0...Int(duration * 120) {
            let t = Double(i) / 120, k = max(1, stops.firstIndex { $0.0 >= t } ?? stops.count - 1)
            let a = stops[k - 1], b = stops[k], u = (t - a.0) / (b.0 - a.0), e = u * u * (3 - 2 * u)
            events.append(.move(start + t, pixel(a.1 + (b.1 - a.1) * e)))
        }
        for (t, p) in [(3.5, targets[0]), (8.0, targets[1])] { events += [.down(start + t, pixel(p)), .up(start + t + 0.1, pixel(p))] }
        try (events.map(\.line).joined(separator: "\n") + "\n").write(to: Recording.events(in: folder), atomically: true, encoding: .utf8)
        try Recording.write(Project(strength: .medium), to: folder)
    }

    private static func paint(_ buffer: CVPixelBuffer) {
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let w = CVPixelBufferGetWidth(buffer), h = CVPixelBufferGetHeight(buffer)
        let g = CGContext(data: CVPixelBufferGetBaseAddress(buffer), width: w, height: h, bitsPerComponent: 8,
                          bytesPerRow: CVPixelBufferGetBytesPerRow(buffer), space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue)!
        g.setFillColor(rgb(0xF5F6F7))
        g.fill(CGRect(x: 0, y: 0, width: w, height: h))
        g.setFillColor(rgb(0xD5DADF))
        for x in stride(from: 0, to: w, by: 100) { g.fill(CGRect(x: x, y: 0, width: 2, height: h)) }
        for y in stride(from: 0, to: h, by: 100) { g.fill(CGRect(x: 0, y: y, width: w, height: 2)) }
        for (p, color) in zip(targets, [0xE0523F, 0x2F7DC1, 0x3E9B62] as [UInt32]) {
            let c = CGPoint(x: p.x * Double(w), y: (1 - p.y) * Double(h))
            g.setFillColor(rgb(color))
            g.fillEllipse(in: CGRect(x: c.x - 60, y: c.y - 60, width: 120, height: 120))
        }
    }

    private static func tone(at time: CMTime, frames: Int) -> CMSampleBuffer? {
        guard let format = AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 48_000, channels: 2, interleaved: true) else { return nil }
        var samples = [Int16]()
        for i in 0..<frames {
            let v = Int16(3000 * sin((time.seconds + Double(i) / 48_000) * 440 * 2 * .pi))
            samples += [v, v]
        }
        let bytes = samples.count * 2
        guard let block = try? CMBlockBuffer(length: bytes), (try? samples.withUnsafeBytes { try block.replaceDataBytes(with: $0) }) != nil else { return nil }
        return try? CMSampleBuffer(dataBuffer: block, formatDescription: format.formatDescription, numSamples: frames,
                                   presentationTimeStamp: time, packetDescriptions: [])
    }
}
