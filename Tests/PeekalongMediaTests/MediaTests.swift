import AVFoundation
import XCTest
@testable import PeekalongCore
@testable import PeekalongMedia

final class MediaTests: XCTestCase {
    private var dir: URL!
    override func setUpWithError() throws {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func fixture() async throws -> Recording {
        let url = dir.appendingPathComponent("a.peekalong")
        try await Fixture.make(at: url)
        return try await Recording.load(url)
    }

    private func pixel(_ image: CGImage, _ x: Double, _ y: Double) -> [Int] {
        var px = [UInt8](repeating: 0, count: 4)
        let g = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4, space: image.colorSpace!,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        g.draw(image, in: CGRect(x: -x * Double(image.width), y: -(1 - y) * Double(image.height), width: Double(image.width), height: Double(image.height)))
        return px.prefix(3).map(Int.init)
    }

    private func frame(_ asset: AVAsset, _ t: Double, _ composition: AVVideoComposition? = nil) async throws -> CGImage {
        let g = AVAssetImageGenerator(asset: asset)
        g.videoComposition = composition
        g.requestedTimeToleranceBefore = .zero
        g.requestedTimeToleranceAfter = .zero
        return try await g.image(at: CMTime(seconds: t, preferredTimescale: 600)).image
    }

    func testStillScreenKeepsFullDuration() async throws {
        let r = try await fixture()
        XCTAssertEqual(r.duration, 14, accuracy: 0.05)
        XCTAssertEqual(r.size, CGSize(width: 1600, height: 1000))
        XCTAssertFalse(r.project.zooms!.isEmpty)
    }

    func testExportMatchesPreviewAndTrim() async throws {
        var r = try await fixture()
        r.project.clips = [Clip(start: 2, end: 10)]
        let out = dir.appendingPathComponent("out.mp4")
        try await Exporter.export(r, to: out)
        let exported = AVURLAsset(url: out), raw = AVURLAsset(url: r.movie)
        let video = try await exported.loadTracks(withMediaType: .video)[0], audio = try await exported.loadTracks(withMediaType: .audio)
        let duration = try await exported.load(.duration).seconds, fps = try await video.load(.nominalFrameRate)
        XCTAssertEqual(duration, 8, accuracy: 0.05)
        XCTAssertEqual(fps, 60, accuracy: 0.5) // smooth motion over a still source
        XCTAssertEqual(audio.count, 1)
        let track = try await raw.loadTracks(withMediaType: .video)[0].trackID
        for t in [0.5, 1.6, 5.0, 6.5] {
            let a = try await frame(exported, t), b = try await frame(raw, t + 2, r.composition(track: track, shortSide: 1080))
            XCTAssertEqual(a.width, b.width)
            for (x, y) in [(0.01, 0.01), (0.3, 0.3), (0.5, 0.5), (0.71, 0.63), (0.99, 0.99)] {
                for (p, q) in zip(pixel(a, x, y), pixel(b, x, y)) { XCTAssertEqual(Double(p), Double(q), accuracy: 12, "t=\(t) at \(x),\(y)") }
            }
        }
    }

    /// The red target must appear where the camera says it is, which catches flipped or offset maths.
    func testPictureFollowsCamera() async throws {
        var r = try await fixture()
        r.project.style.frame = .none
        let raw = AVURLAsset(url: r.movie), track = try await raw.loadTracks(withMediaType: .video)[0].trackID
        let view = r.scene.camera.viewport(at: 4.2)
        XCTAssertGreaterThan(view.scale, 1.3)
        // Just left of the target's centre, clear of the pointer.
        let q = (Fixture.targets[0] - V2(0.02, 0) - view.origin) / view.size
        let c = pixel(try await frame(raw, 4.2, r.composition(track: track, shortSide: 1080)), q.x, q.y)
        XCTAssertGreaterThan(c[0], 180); XCTAssertLessThan(c[2], 110)
    }

    func testLibraryListsRenamesAndMigrates() async throws {
        let r = try await fixture()
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("broken.peekalong"), withIntermediateDirectories: true)
        try Recording.rename(r.url, to: "  Demo / one ")
        let all = await Recording.all(in: dir)
        XCTAssertEqual(all.count, 2)
        XCTAssertEqual(all[0].title, "Demo / one")
        XCTAssertEqual(all[0].duration ?? 0, 14, accuracy: 0.05)
        XCTAssertNil(all[1].duration)
        let thumbnail = try await Recording.thumbnail(r.url)
        XCTAssertEqual(min(thumbnail.width, thumbnail.height), 400)

        var old = r.project
        old.version = 1
        old.zooms = []
        old.hasEditedZooms = true
        try Recording.write(old, to: r.url)
        let edited = try await Recording.load(r.url)
        XCTAssertEqual(edited.project.zooms, [], "zooms edited by hand must survive an update")
        old.hasEditedZooms = nil
        try Recording.write(old, to: r.url)
        let reopened = try await Recording.load(r.url)
        XCTAssertFalse(reopened.project.zooms!.isEmpty)
        XCTAssertEqual(reopened.project.version, Project.currentVersion)
    }

    /// Counts pixels that differ from a frame with the cursor hidden.
    func testCursorStyleAndSizeChangeThePicture() async throws {
        var r = try await fixture()
        r.project.strength = .off
        let raw = AVURLAsset(url: r.movie), track = try await raw.loadTracks(withMediaType: .video)[0].trackID
        func bytes(_ style: CursorStyle, _ size: Double) async throws -> [UInt8] {
            r.project.style.cursor = style
            r.project.style.cursorSize = size
            let image = try await frame(raw, 1, r.composition(track: track, shortSide: 500))
            var px = [UInt8](repeating: 0, count: image.width * image.height * 4)
            CGContext(data: &px, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: image.width * 4,
                      space: image.colorSpace!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
                .draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            return px
        }
        let hidden = try await bytes(.hidden, 1)
        func area(_ style: CursorStyle, _ size: Double) async throws -> Int {
            zip(try await bytes(style, size), hidden).reduce(0) { $0 + (abs(Int($1.0) - Int($1.1)) > 12 ? 1 : 0) }
        }
        for style in CursorStyle.allCases where style != .hidden {
            let small = try await area(style, 1), large = try await area(style, 3)
            XCTAssertGreaterThan(small, 50, "\(style)")
            XCTAssertGreaterThan(large, small * 5, "\(style)")
        }
    }

    @MainActor func testEventRecorderWritesALoadableLog() async throws {
        let url = dir.appendingPathComponent("events.txt")
        let recorder = try EventRecorder(url: url, area: .fixed(CGRect(x: 0, y: 0, width: 100_000, height: 100_000)))
        recorder.start()
        recorder.setOrigin(EventRecorder.now)
        try await Task.sleep(for: .milliseconds(300))
        recorder.stop()
        let log = EventLog(text: try String(contentsOf: url, encoding: .utf8))
        XCTAssertNotNil(CursorTrack(log: log, duration: 0.3).sample(at: 0.1))
    }

    func testLayoutIsEvenAndNeverEnlarges() {
        for size in [CGSize(width: 2560, height: 1664), CGSize(width: 641, height: 377), CGSize(width: 800, height: 3001)] {
            for frame in FrameStyle.allCases {
                let l = Layout(source: size, frame: frame, shortSide: 1080)
                XCTAssertEqual(Int(l.canvas.width) % 2, 0); XCTAssertEqual(Int(l.canvas.height) % 2, 0)
                XCTAssertLessThanOrEqual(l.content.width, size.width + 1)
                XCTAssertLessThanOrEqual(min(l.canvas.width, l.canvas.height), 1080)
            }
        }
    }

    func testFailedExportLeavesExistingFileAlone() async throws {
        let r = try await fixture(), out = dir.appendingPathComponent("keep.mp4")
        try Data("old".utf8).write(to: out)
        // Stop at many different moments: tearing down the reader mid-read is what crashes.
        for delay in stride(from: 0, to: 400, by: 50) {
            let task = Task { try await Exporter.export(r, to: out) }
            try await Task.sleep(for: .milliseconds(delay))
            task.cancel()
            do { try await task.value; XCTFail("expected cancellation") } catch { XCTAssertTrue(error is CancellationError, "\(error)") }
        }
        XCTAssertEqual(try Data(contentsOf: out), Data("old".utf8))
    }

    private func colors(_ image: CGImage, _ at: [(Double, Double)]) -> [[Int]] { at.map { pixel(image, $0.0, $0.1) } }
    private func far(_ a: [Int], _ b: [Int]) -> Int { zip(a, b).map { abs($0 - $1) }.max()! }

    func testOldTrimBecomesAClip() async throws {
        let r = try await fixture()
        var old = r.project
        old.clips = nil
        old.trim = Trim(start: 2, end: 10)
        try Recording.write(old, to: r.url)
        let opened = try await Recording.load(r.url)
        XCTAssertEqual(opened.clips.map(\.start), [2]); XCTAssertEqual(opened.clips.map(\.end), [10])
        XCTAssertNil(opened.project.trim)
    }

    /// Reordered, repeated, sped up and muted pieces, cut in the middle of frames the still screen holds for ages.
    func testClipsExportInOrderAtTheirSpeed() async throws {
        var r = try await fixture()
        r.project.clips = [Clip(start: 7.3, end: 9.3), Clip(start: 3.1, end: 6.1, speed: 2), Clip(start: 3.1, end: 4.1, speed: 0.5, isMuted: true), Clip(start: 0.33, end: 0.83)]
        let out = dir.appendingPathComponent("clips.mp4"), map = r.map
        XCTAssertEqual(map.duration, 6, accuracy: 1e-9)
        try await Exporter.export(r, to: out)
        let exported = AVURLAsset(url: out), raw = AVURLAsset(url: r.movie)
        let length = try await exported.load(.duration).seconds
        XCTAssertEqual(length, 6, accuracy: 0.06)
        let track = try await raw.loadTracks(withMediaType: .video)[0].trackID, whole = r.composition(track: track, shortSide: 1080)
        let spots = [(0.01, 0.01), (0.2, 0.25), (0.5, 0.5), (0.71, 0.63), (0.9, 0.9)]
        for t in [0.02, 1.0, 1.97, 2.03, 2.8, 3.6, 5.2, 5.6, 5.95] {
            let a = colors(try await frame(exported, t), spots)
            // Exported frames land on 1/60 s steps, so compare with the step before too.
            let near = [t, (t * 60).rounded(.down) / 60]
            var best = 255
            for n in near { best = min(best, zip(a, colors(try await frame(raw, map.source(at: n), whole), spots)).map { far($0, $1) }.max()!) }
            XCTAssertLessThan(best, 25, "t=\(t)")
        }
        // Loudness: heard at normal and double speed, silent while muted.
        let peaks = try await loudness(exported, length: 6)
        XCTAssertGreaterThan(peaks[2], 1000); XCTAssertGreaterThan(peaks[5], 1000)
        XCTAssertLessThan(peaks[9], 50); XCTAssertLessThan(peaks[8], 50)
    }

    /// The loudest sample in each half second.
    private func loudness(_ asset: AVAsset, length: Double) async throws -> [Int] {
        let reader = try AVAssetReader(asset: asset), track = try await asset.loadTracks(withMediaType: .audio)[0]
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [AVFormatIDKey: kAudioFormatLinearPCM, AVLinearPCMBitDepthKey: 16, AVLinearPCMIsFloatKey: false,
                                                                             AVLinearPCMIsBigEndianKey: false, AVLinearPCMIsNonInterleaved: false, AVNumberOfChannelsKey: 1, AVSampleRateKey: 48_000])
        reader.add(output)
        reader.startReading()
        var peaks = [Int](repeating: 0, count: Int(length * 2) + 2)
        while let s = output.copyNextSampleBuffer() {
            var samples = [Int16](repeating: 0, count: s.numSamples)
            _ = samples.withUnsafeMutableBytes { CMBlockBufferCopyDataBytes(s.dataBuffer!, atOffset: 0, dataLength: $0.count, destination: $0.baseAddress!) }
            for (i, v) in samples.enumerated() {
                let slot = Int((s.presentationTimeStamp.seconds + Double(i) / 48_000) * 2)
                if peaks.indices ~= slot { peaks[slot] = max(peaks[slot], abs(Int(v))) }
            }
        }
        return peaks
    }

    func testShowcaseChangesOnlyTheSurroundingsWhileZoomed() async throws {
        var r = try await fixture()
        r.project.style.frame = .none
        r.project.style.cursor = .hidden
        r.project.style.showcaseSize = 0.4
        r.project.zooms = [ZoomSegment(start: 2, end: 7, scale: 1.5, point: Fixture.targets[2])]
        let raw = AVURLAsset(url: r.movie), track = try await raw.loadTracks(withMediaType: .video)[0].trackID
        func shot(_ mode: Showcase, _ t: Double) async throws -> CGImage {
            r.project.style.showcase = mode
            return try await frame(raw, t, r.composition(track: track, shortSide: 500))
        }
        let edges = stride(from: 0.02, to: 0.98, by: 0.007).map { ($0, 0.06) }, middle = stride(from: 0.36, to: 0.64, by: 0.02).map { ($0, 0.5) }
        let plain = try await shot(.off, 4.5), before = try await shot(.off, 1)
        for mode in Showcase.allCases where mode != .off {
            let on = try await shot(mode, 4.5), early = try await shot(mode, 1)
            XCTAssertLessThan(zip(colors(on, middle), colors(plain, middle)).map { far($0, $1) }.max()!, 6, "\(mode)")
            XCTAssertGreaterThan(zip(colors(on, edges), colors(plain, edges)).map { far($0, $1) }.max()!, 10, "\(mode)")
            XCTAssertLessThan(zip(colors(early, edges), colors(before, edges)).map { far($0, $1) }.max()!, 3, "\(mode) must wait for a zoom")
        }
        r.project.zooms![0].showcase = false
        let excluded = try await shot(.dim, 4.5)
        XCTAssertLessThan(zip(colors(excluded, edges), colors(plain, edges)).map { far($0, $1) }.max()!, 3)
    }

    func testCaptionsAreDrawnOnlyWhileSpokenAndCanBeHidden() async throws {
        var r = try await fixture()
        r.project.strength = .off
        r.project.captions = [Caption(words: [Word("Hello", start: 1, end: 1.5), Word("there", start: 1.5, end: 2)])]
        let raw = AVURLAsset(url: r.movie), track = try await raw.loadTracks(withMediaType: .video)[0].trackID
        func changed(_ t: Double) async throws -> Int {
            let spots = stride(from: 0.35, to: 0.65, by: 0.01).flatMap { x in stride(from: 0.8, to: 1, by: 0.02).map { (x, $0) } }
            let on = colors(try await frame(raw, t, r.composition(track: track, shortSide: 500)), spots)
            var bare = r
            bare.project.captions = nil
            let off = colors(try await frame(raw, t, bare.composition(track: track, shortSide: 500)), spots)
            return zip(on, off).filter { far($0, $1) > 12 }.count
        }
        for style in CaptionStyle.allCases {
            for animation in CaptionAnimation.allCases {
                r.project.style.captions.style = style
                r.project.style.captions.animation = animation
                let during = try await changed(1.7), before = try await changed(0.8)
                XCTAssertGreaterThan(during, 5, "\(style) \(animation)"); XCTAssertEqual(before, 0)
            }
        }
        r.project.hidesCaptions = true
        let hidden = try await changed(1.7)
        XCTAssertEqual(hidden, 0)
    }

    func testARecordingWithoutSoundSaysSo() async throws {
        let url = dir.appendingPathComponent("silent.peekalong")
        try await Fixture.make(at: url, duration: 2, audio: false)
        let r = try await Recording.load(url)
        do { _ = try await Transcriber.captions(for: r); XCTFail("expected an error") } catch Transcriber.Failure.noSound {}
    }
}
