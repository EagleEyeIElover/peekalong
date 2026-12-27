import AppKit
import AVFoundation
import PeekalongCore
import PeekalongMedia

let usage = """
peekalong-cli fixture <folder.peekalong>          make a synthetic recording
peekalong-cli render <folder.peekalong> <out.mp4> export it [--full]
peekalong-cli captions <folder.peekalong>         transcribe it and save the captions
peekalong-cli cursors <out.png>                   draw every cursor style
peekalong-cli inspect <folder.peekalong> [step]    print cursor and view over time; changes nothing
peekalong-cli score <events.txt> <seconds>        measure how well the view follows a cursor log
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
        print(String(format: "%.1f s of video in %.1f s, %d zooms", recording.map.duration, -start.timeIntervalSinceNow, recording.project.zooms?.count ?? 0))
    case ("captions", 2):
        var recording = try await Recording.load(URL(fileURLWithPath: args[1]))
        let captions = try await Transcriber.captions(for: recording)
        recording.project.captions = captions
        try recording.save()
        for c in captions { print(String(format: "%6.2f-%.2f  ", c.start, c.end) + c.text) }
    case ("cursors", 2):
        let styles = CursorStyle.allCases.compactMap { CursorArt.picture($0, height: 200) }
        let g = CGContext(data: nil, width: 200 * styles.count, height: 200, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpace(name: CGColorSpace.sRGB)!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        g.setFillColor(gray: 0.7, alpha: 1)
        g.fill(CGRect(x: 0, y: 0, width: 200 * styles.count, height: 200))
        for (i, image) in styles.enumerated() { g.draw(image, in: CGRect(x: 200 * i, y: 0, width: 200, height: 200)) }
        try NSBitmapImageRep(cgImage: g.makeImage()!).representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[1]))
    case ("inspect", 2...3):
        let r = try await Recording.load(URL(fileURLWithPath: args[1]), saving: false), scene = r.scene
        for g in r.cursor.gestureTimes { print(String(format: "gesture %.2f-%.2f  around %.2f,%.2f", g.start, g.end, g.center.x, g.center.y)) }
        for z in r.project.zooms ?? [] { print(String(format: "zoom %.2f-%.2f  %.2fx", z.start, z.end, z.scale)) }
        for p in r.log.presses { print(String(format: "click %.2f  at %.2f,%.2f  view %.2fx", p.down, p.point.x, p.point.y, scene.camera.viewport(at: p.down).scale)) }
        for t in stride(from: 0, through: r.duration, by: args.count > 2 ? Double(args[2]) ?? 0.5 : 0.5) {
            let v = scene.camera.viewport(at: t), c = scene.cursor.sample(at: t)?.point ?? V2(0.5, 0.5), q = (c - v.origin) / v.size
            print(String(format: "%6.2f  cursor %.2f,%.2f  view %.2fx  cursor in view %.2f,%.2f", t, c.x, c.y, v.scale, q.x, q.y))
        }
    case ("score", 3):
        guard let duration = Double(args[2]) else { fail(usage) }
        let log = EventLog(text: try String(contentsOfFile: args[1], encoding: .utf8)), cursor = CursorTrack(log: log, duration: duration)
        let zooms = AutoZoom.plan(cursor: cursor, keys: log.keys, duration: duration, strength: .medium)
        let camera = CameraTrack(cursor: cursor, zooms: zooms, strength: .medium)
        var rough = 0.0, sharpest = 0.0, held = 0, longest = 0
        var zoomed = 0, lost = 0, off = 0.0, peak = 1.0, pan = 0.0, last = camera.viewport(at: 0), n = 0
        for i in 0..<Int(duration * 120) {
            let t = Double(i) / 120, v = camera.viewport(at: t)
            guard let c = cursor.sample(at: t)?.point else { continue }
            let q = (c - v.origin) / v.size
            // Near a screen edge the view can't centre, so count only distance it could have closed.
            let best = V2(min(max(c.x, v.size / 2), 1 - v.size / 2), min(max(c.y, v.size / 2), 1 - v.size / 2))
            if v.scale > 1.2 { zoomed += 1; let d = (v.center - best) / v.size; off += max(abs(d.x), abs(d.y)) }
            if q.x < 0 || q.y < 0 || q.x > 1 || q.y > 1 { lost += 1 }
            // How hard the drawn cursor changes speed or direction, in screens per second squared.
            if let a = cursor.sample(at: t - 1 / 30.0)?.point, let b = cursor.sample(at: t + 1 / 30.0)?.point, t > 0.1, t < duration - 0.1 {
                let d = (a + b - 2 * c) * 900, force = (d * d).sum().squareRoot()
                rough += force; sharpest = max(sharpest, force)
            }
            held = v.scale > 1.2 ? held + 1 : 0
            longest = max(longest, held)
            let m = v.center - last.center; pan = max(pan, abs(m.x) * 120, abs(m.y) * 120)
            peak = max(peak, v.scale); last = v; n += 1
        }
        let clicks = log.presses.map { String(format: "%.2f", camera.viewport(at: $0.down).scale) }.joined(separator: " ")
        print(String(format: "zooms %d  zoomed %3d%%  peak %.2fx  off-centre %2d%%  lost %.2fs  max pan %.2f/s  longest %.1fs  cursor %.1f avg %.0f max  at clicks: ", zooms.count, zoomed * 100 / max(n, 1), peak,
                     zoomed > 0 ? Int(off / Double(zoomed) * 100) : 0, Double(lost) / 120, pan, Double(longest) / 120, rough / Double(max(n, 1)), sharpest) + clicks)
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
