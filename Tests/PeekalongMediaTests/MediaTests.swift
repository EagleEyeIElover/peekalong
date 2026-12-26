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
        r.project.trim = Trim(start: 2, end: 10)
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
}
