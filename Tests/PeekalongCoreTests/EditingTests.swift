import XCTest
@testable import PeekalongCore

final class ClipTests: XCTestCase {
    private let whole = [Clip(start: 0, end: 10)]

    func testSplitKeepsEverySecond() {
        var clips = whole
        let right = clips.split(at: 4)
        XCTAssertEqual(clips.count, 2)
        XCTAssertEqual(clips[1].id, right)
        XCTAssertNotEqual(clips[0].id, clips[1].id)
        XCTAssertEqual(TimeMap(clips).duration, 10, accuracy: 1e-9)
        for t in stride(from: 0, to: 10, by: 0.37) { XCTAssertEqual(TimeMap(clips).source(at: t), t, accuracy: 1e-9) }
        XCTAssertNil(clips.split(at: 4)) // already cut there
        XCTAssertNil(clips.split(at: 0.05)) // sliver
    }

    func testRemovingTheMiddleClosesTheGap() {
        var clips = whole
        clips.split(at: 3)
        clips.split(at: 6)
        clips.remove(at: 1)
        let map = TimeMap(clips)
        XCTAssertEqual(map.duration, 7, accuracy: 1e-9)
        XCTAssertEqual(map.source(at: 2.9), 2.9, accuracy: 1e-9)
        XCTAssertEqual(map.source(at: 3), 6, accuracy: 1e-9)
        XCTAssertEqual(map.source(at: 99), 10, accuracy: 1e-9)
    }

    func testSpeedCopiesAndSpans() {
        var fast = Clip(start: 2, end: 6)
        fast.speed = 2
        let map = TimeMap([Clip(start: 0, end: 4), fast, fast.duplicated()])
        XCTAssertEqual(map.starts, [0, 4, 6, 8])
        XCTAssertEqual(map.source(at: 5), 4, accuracy: 1e-9)
        let spans = map.spans(from: 3, to: 5) // appears in every copy
        XCTAssertEqual(spans.map(\.start), [3, 4.5, 6.5])
        XCTAssertEqual(spans.map(\.end), [4, 5.5, 7.5])
    }

    func testMoveAndTrim() {
        var clips = whole
        clips.split(at: 3); clips.split(at: 6)
        let ids = clips.map(\.id)
        clips.move(ids[0], to: 3)
        XCTAssertEqual(clips.map(\.id), [ids[1], ids[2], ids[0]])
        clips.move(ids[0], to: 0)
        XCTAssertEqual(clips.map(\.id), ids)
        clips.trim(ids[0], end: 99, duration: 10)
        XCTAssertEqual(clips[0].end, 6) // took over the next clip, and stops there
        clips.trim(ids[2], end: 99, duration: 10)
        XCTAssertEqual(clips.last!.end, 10)
        clips.trim(ids[2], start: 50, duration: 10)
        XCTAssertEqual(clips.last!.start, 9.9, accuracy: 1e-9)
        XCTAssertEqual([Clip(start: 5, end: 5), Clip(start: .nan, end: 2), Clip(start: 8, end: 40)].cleaned(duration: 10).map(\.end), [10])
        XCTAssertEqual(TimeMap([]).source(at: 1), 0)
    }
}

final class CaptionTests: XCTestCase {
    private func words(_ text: String, each: Double = 0.3) -> [Word] {
        text.split(separator: " ").enumerated().map { Word(String($1), start: Double($0) * each, end: Double($0 + 1) * each) }
    }

    func testLinesBreakAtSentencesPausesAndLength() {
        let lines = Caption.lines(from: words("Open the settings. Then choose a colour and press the large save button at the bottom"))
        XCTAssertEqual(lines[0].text, "Open the settings.")
        XCTAssertGreaterThan(lines.count, 2)
        for l in lines { XCTAssertLessThanOrEqual(l.text.count, 43) }
        for (a, b) in zip(lines, lines.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start + 1e-9) }
        XCTAssertEqual(Caption.lines(from: [Word("one", start: 0, end: 0.3), Word("two", start: 2, end: 2.3)]).count, 2)
        XCTAssertTrue(Caption.lines(from: []).isEmpty)
    }

    func testRewordingKeepsTiming() {
        var c = Caption(words: words("choose a color"))
        c.setText("choose a colour")
        XCTAssertEqual(c.words[2].text, "colour"); XCTAssertEqual(c.words[2].start, 0.6, accuracy: 1e-9)
        c.setText("pick any colour you like")
        XCTAssertEqual(c.words.count, 5)
        XCTAssertEqual(c.start, 0, accuracy: 1e-9); XCTAssertEqual(c.end, 0.9, accuracy: 1e-9)
        c.setText("   ")
        XCTAssertEqual(c.words.count, 5)
    }
}

final class ShowcaseTests: XCTestCase {
    private func still(_ p: V2) -> CursorTrack {
        CursorTrack(log: EventLog((0...1200).map { .move(Double($0) / 120, p) }), duration: 10)
    }

    func testFixedPointWinsOverCursor() {
        let camera = CameraTrack(cursor: still(V2(0.1, 0.1)), zooms: [ZoomSegment(start: 2, end: 8, scale: 2, point: V2(0.7, 0.6))], strength: .medium)
        let v = camera.viewport(at: 5)
        XCTAssertEqual(v.scale, 2, accuracy: 0.01)
        XCTAssertEqual(v.center.x, 0.7, accuracy: 0.01)
        XCTAssertEqual(v.center.y, 0.6, accuracy: 0.01)
    }

    func testSpotlightFadesWithZoomAndCanBeSkipped() {
        var zooms = [ZoomSegment(start: 1, end: 4.5, scale: 2), ZoomSegment(start: 6, end: 9.5, scale: 2)]
        zooms[1].showcase = false
        let camera = CameraTrack(cursor: still(V2(0.95, 0.5)), zooms: zooms, strength: .medium)
        XCTAssertEqual(camera.spotlight(at: 0.5).amount, 0, accuracy: 1e-6)
        XCTAssertGreaterThan(camera.spotlight(at: 2.7).amount, 0.95)
        XCTAssertEqual(camera.spotlight(at: 2.7).point.x, 0.95, accuracy: 0.01) // the real thing, not the view's middle
        XCTAssertEqual(camera.spotlight(at: 7.7).amount, 0, accuracy: 1e-6)
        for i in 1..<1200 { // no sudden jumps
            XCTAssertLessThan(abs(camera.spotlight(at: Double(i) / 120).amount - camera.spotlight(at: Double(i - 1) / 120).amount), 0.05)
        }
    }

    func testGrowingAClipTakesFromItsNeighbourInsteadOfRepeatingIt() {
        var clips = [Clip(start: 0, end: 4), Clip(start: 5, end: 10)]
        let a = clips[0].id, b = clips[1].id
        clips.trim(a, end: 4.5, duration: 10); XCTAssertEqual(clips.map(\.start), [0, 5]) // what was trimmed away comes back first
        clips.trim(a, end: 7, duration: 10); XCTAssertEqual(clips.map(\.end), [7, 10]); XCTAssertEqual(clips[1].start, 7)
        clips.trim(b, start: 3, duration: 10); XCTAssertEqual(clips.map(\.end), [3, 10]); XCTAssertEqual(clips[1].start, 3)
        var whole = clips
        whole.trim(a, end: 99, duration: 10); XCTAssertEqual(whole.map(\.id), [a]); XCTAssertEqual(whole[0].end, 10)
        clips.trim(b, start: -5, duration: 10); XCTAssertEqual(clips.map(\.id), [b]); XCTAssertEqual(clips[0].start, 0)
        // Clips that aren't in their original order are separate, and may overlap.
        var swapped = [Clip(start: 5, end: 8), Clip(start: 0, end: 4)]
        swapped.trim(swapped[0].id, end: 99, duration: 10); XCTAssertEqual(swapped.map(\.end), [10, 4])
    }
}
