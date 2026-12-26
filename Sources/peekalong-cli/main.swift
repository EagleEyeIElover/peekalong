import AppKit
import AVFoundation
import PeekalongCore
import PeekalongMedia

let usage = """
peekalong-cli fixture <folder.peekalong>          make a synthetic recording
peekalong-cli render <folder.peekalong> <out.mp4> export it [--full]
peekalong-cli frame <video> <seconds> <out.png>   save one frame
peekalong-cli record <seconds> <folder>           record the main display (needs screen permission)
"""

func fail(_ message: String) -> Never { FileHandle.standardError.write(Data((message + "\n").utf8)); exit(1) }

@MainActor func run(_ args: [String]) async throws {
    switch (args.first, args.count) {
    case ("fixture", 2): try await Fixture.make(at: URL(fileURLWithPath: args[1]))
    case ("render", 3...4):
        let recording = try await Recording.load(URL(fileURLWithPath: args[1])), start = Date()
        try await Exporter.export(recording, to: URL(fileURLWithPath: args[2]), size: args.contains("--full") ? .full : .hd)
        print(String(format: "%.1f s of video in %.1f s, %d zooms", recording.trim.duration, -start.timeIntervalSinceNow, recording.project.zooms?.count ?? 0))
    case ("frame", 4):
        let generator = AVAssetImageGenerator(asset: AVURLAsset(url: URL(fileURLWithPath: args[1])))
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let image = try await generator.image(at: CMTime(seconds: Double(args[2]) ?? 0, preferredTimescale: 600)).image
        try NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[3]))
    case ("record", 3):
        guard CGPreflightScreenCaptureAccess() else { fail("Screen recording permission is not granted.") }
        let engine = CaptureEngine(options: CaptureOptions(source: .display(CGMainDisplayID()), systemAudio: true), library: URL(fileURLWithPath: args[2]))
        try await engine.start()
        try await Task.sleep(for: .seconds(Double(args[1]) ?? 5))
        try await engine.stop()
        print(engine.folder.path)
    default: fail(usage)
    }
}

Task { @MainActor in
    do { try await run(Array(CommandLine.arguments.dropFirst())); exit(0) } catch { fail(error.localizedDescription) }
}
NSApplication.shared.setActivationPolicy(.prohibited)
NSApplication.shared.run()
