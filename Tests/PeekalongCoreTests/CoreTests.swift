import XCTest
@testable import PeekalongCore

private struct LCG: RandomNumberGenerator {
    var s: UInt64
    mutating func next() -> UInt64 { s = s &* 6364136223846793005 &+ 1442695040888963407; return s ^ (s >> 31) }
}

private func track(_ duration: Double, presses: [(Double, Double)] = [], _ path: (Double) -> V2) -> CursorTrack {
    var events: [EventLog.Event] = [.origin(0)]
    for i in 0...Int(duration * 120) { let t = Double(i) / 120; events.append(.move(t, path(t))) }
    for p in presses { events.append(.down(p.0, path(p.0))); events.append(.up(p.1, path(p.1))) }
    return CursorTrack(log: EventLog(events), duration: duration)
}

/// Random mixture of rests, drifts, flicks and teleports.
private func fuzz(_ seed: UInt64, duration: Double = 25, clicks: Bool = true) -> CursorTrack {
    var r = LCG(s: seed)
    var knots: [(Double, V2)] = [(0, V2(0.5, 0.5))]
    while knots.last!.0 < duration {
        let gap = [0.001, 0.1, 0.4, 1.5, 3].randomElement(using: &r)!
        let p = Bool.random(using: &r) ? knots.last!.1 : V2(.random(in: 0...1, using: &r), .random(in: 0...1, using: &r))
        knots.append((knots.last!.0 + gap, p))
    }
    var i = 0
    let presses = (0..<8).map { _ in Double.random(in: 0...duration - 1, using: &r) }.sorted().map { ($0, $0 + 0.1) }
    return track(duration, presses: clicks ? presses : []) { t in
        if t < knots[i].0 { i = 0 }
        while knots[i + 1].0 < t { i += 1 }
        let a = knots[i], b = knots[i + 1]
        return a.1 + (b.1 - a.1) * ((t - a.0) / (b.0 - a.0))
    }
}

final class CameraTests: XCTestCase {
    /// Always in bounds, and the cursor is only ever out of view for a blink, even in wild random movement.
    func testViewStaysInBoundsAndKeepsCursorVisible() {
        for seed in 1...25 as ClosedRange<UInt64> {
            for strength in [ZoomStrength.gentle, .medium, .close] {
                let cursor = fuzz(seed), top = strength.config.scale
                let planned = AutoZoom.plan(cursor: cursor, duration: 25, strength: strength)
                let manual = [ZoomSegment(start: 2, end: 9, scale: top), ZoomSegment(start: 9, end: 23, scale: top * 1.2)]
                for zooms in [planned, manual] {
                    let camera = CameraTrack(cursor: cursor, zooms: zooms, strength: strength)
                    var lost = 0
                    for (i, p) in cursor.clamped.enumerated() {
                        let v = camera.viewport(at: Double(i) / 120)
                        var ok = v.scale >= 1 && v.scale <= top * 1.2 + 1e-9, seen = true
                        for k in 0..<2 {
                            ok = ok && v.origin[k] >= -1e-9 && v.origin[k] + v.size <= 1 + 1e-9
                            // Within 3% of a screen edge counts as 3% in.
                            let x = min(max(p[k], 0.031), 0.969)
                            seen = seen && x >= v.origin[k] && x <= v.origin[k] + v.size
                        }
                        lost = seen ? 0 : lost + 1
                        guard ok, lost <= 14 else { return XCTFail("seed \(seed) \(strength) t=\(Double(i) / 120) lost=\(lost) \(v) \(p)") }
                    }
                }
            }
        }
    }

    func testMotionIsGentle() {
        for seed in 1...25 as ClosedRange<UInt64> {
            let cursor = fuzz(seed), cfg = ZoomStrength.medium.config
            let camera = CameraTrack(cursor: cursor, zooms: AutoZoom.plan(cursor: cursor, duration: 25, strength: .medium), strength: .medium)
            var last = camera.viewport(at: 0), lastRate = 0.0
            for i in 1...3000 {
                let v = camera.viewport(at: Double(i) / 120), rate = log(v.scale / last.scale) * 120, d = v.center - last.center
                guard abs(rate) <= log(cfg.scale) * 8 / (3 * cfg.transition) * 1.05, abs(rate - lastRate) < 0.08,
                      max(abs(d.x), abs(d.y)) * 120 < 1.8 else { return XCTFail("too abrupt: seed \(seed) t=\(Double(i) / 120)") }
                last = v; lastRate = rate
            }
        }
    }

    func testStartsAndEndsWide() {
        let c = track(10, presses: [(0.1, 0.2), (5, 5.1), (9.2, 9.3)]) { _ in V2(0.9, 0.1) }
        let camera = CameraTrack(cursor: c, zooms: AutoZoom.plan(cursor: c, duration: 10, strength: .medium), strength: .medium)
        XCTAssertEqual(camera.viewport(at: 0).scale, 1, accuracy: 1e-9)
        XCTAssertEqual(camera.viewport(at: 10).scale, 1, accuracy: 1e-9)
    }

    func testJitterInsideDeadZoneDoesNotMoveCamera() {
        let c = track(20) { V2(0.5 + 0.02 * sin($0 * 9), 0.5 + 0.02 * cos($0 * 7)) }
        let camera = CameraTrack(cursor: c, zooms: [ZoomSegment(start: 0, end: 20, scale: 1.8)], strength: .medium)
        let a = camera.viewport(at: 8)
        for i in 0..<400 { XCTAssertEqual(camera.viewport(at: 8 + Double(i) / 100).center.x, a.center.x, accuracy: 1e-9) }
    }

    func testDegenerateInput() {
        for d in [0, 0.001, .nan, -1] {
            let c = CursorTrack(log: EventLog(text: "junk\nmove 1 2\nmove nan 0 0\n"), duration: d)
            XCTAssertTrue(AutoZoom.plan(cursor: c, duration: d, strength: .medium).isEmpty)
            let camera = CameraTrack(cursor: c, zooms: [ZoomSegment(start: 0, end: 5, scale: 2)], strength: .medium)
            XCTAssertEqual(camera.viewport(at: 1), .full)
            XCTAssertEqual(camera.viewport(at: .nan), .full)
            XCTAssertNil(c.sample(at: 0))
        }
    }
}

final class PlanTests: XCTestCase {
    func testClickIsZoomedWhenItHappens() {
        let c = track(20, presses: [(8, 8.1)]) { _ in V2(0.7, 0.3) }
        let zooms = AutoZoom.plan(cursor: c, duration: 20, strength: .medium)
        XCTAssertEqual(zooms.count, 1)
        let v = CameraTrack(cursor: c, zooms: zooms, strength: .medium).viewport(at: 8)
        XCTAssertGreaterThan(log(v.scale) / log(1.8), 0.9)
    }

    /// The most common moment in any recording: flick to a button and click it.
    func testQuickMoveThenClickReachesFullZoom() {
        let c = track(14, presses: [(5.8, 5.9)]) { t in
            let u = min(max((t - 5) / 0.5, 0), 1)
            return V2(0.2, 0.3) + V2(0.6, 0.4) * (u * u * (3 - 2 * u))
        }
        let camera = CameraTrack(cursor: c, zooms: AutoZoom.plan(cursor: c, duration: 14, strength: .medium), strength: .medium)
        XCTAssertGreaterThan(camera.viewport(at: 5.8).scale, 1.3)
        for t in [6.7, 7.0] {
            let v = camera.viewport(at: t)
            XCTAssertGreaterThan(v.scale, 1.7)
            // Centred, or as close as the screen edge allows.
            XCTAssertEqual(v.center.x, min(0.8, 1 - v.size / 2), accuracy: 0.05)
            XCTAssertEqual(v.center.y, 0.7, accuracy: 0.05)
        }
    }

    /// Real people often point without clicking. In as the cursor arrives, out once it has stopped.
    func testStoppingZoomsInBrieflyThenOut() {
        let c = track(16) { $0 < 5 ? V2(0.2, 0.3) : V2(0.6, 0.6) }
        let camera = CameraTrack(cursor: c, zooms: AutoZoom.plan(cursor: c, duration: 16, strength: .medium), strength: .medium)
        XCTAssertEqual(camera.viewport(at: 3).scale, 1, accuracy: 0.01)
        XCTAssertGreaterThan(camera.viewport(at: 6).scale, 1.6)
        XCTAssertEqual(camera.viewport(at: 6).center.x, 0.6, accuracy: 0.05)
        XCTAssertEqual(camera.viewport(at: 8).scale, 1, accuracy: 0.01)
    }

    /// Wandering about with a pause now and then must not add up to one endless zoom.
    func testWanderingIsMostlyWide() {
        let c = track(40) { t in V2(0.5 + 0.35 * sin(t * 0.9), 0.5 + 0.35 * sin(t * 1.3 + 1)) }
        let zooms = AutoZoom.plan(cursor: c, duration: 40, strength: .medium)
        XCTAssertLessThan(zooms.reduce(0) { $0 + $1.end - $1.start }, 12)
        for seed in 1...40 as ClosedRange<UInt64> {
            let zooms = AutoZoom.plan(cursor: fuzz(seed, clicks: false), duration: 25, strength: .medium)
            for z in zooms { XCTAssertLessThanOrEqual(z.end - z.start, 7 + 1e-6) }
        }
    }

    /// Clicking far corners in turn should pan between them, not give up and stay wide.
    func testDeliberateClicksInFarCornersAllZoom() {
        let stops = [V2(0.03, 0.03), V2(0.97, 0.03), V2(0.97, 0.97), V2(0.03, 0.97)]
        let c = track(16, presses: [3, 6, 9, 12].map { ($0, $0 + 0.1) }) { t in
            let i = min(3, max(0, Int((t - 1.5) / 3))), from = i == 0 ? V2(0.5, 0.5) : stops[i - 1]
            let u = min(max((t - 1.5 - Double(i) * 3) / 0.7, 0), 1)
            return from + (stops[i] - from) * (u * u * (3 - 2 * u))
        }
        let camera = CameraTrack(cursor: c, zooms: AutoZoom.plan(cursor: c, duration: 16, strength: .medium), strength: .medium)
        for t in [3.0, 6, 9, 12] { XCTAssertGreaterThan(camera.viewport(at: t).scale, 1.7, "click at \(t)") }
    }

    func testParkedCursorStaysWide() {
        XCTAssertTrue(AutoZoom.plan(cursor: track(20) { _ in V2(0.4, 0.4) }, duration: 20, strength: .medium).isEmpty)
    }

    func testWorkingInOneAreaZoomsWithoutClicks() {
        let c = track(20) { $0 > 6 && $0 < 12 ? V2(0.5 + 0.04 * sin($0 * 4), 0.5) : V2(0.5, 0.5) }
        XCTAssertEqual(AutoZoom.plan(cursor: c, duration: 20, strength: .medium).count, 1)
    }

    func testRepeatedLongCrossingsStayWide() {
        let c = track(30, presses: stride(from: 5.0, to: 25, by: 1).map { ($0, $0 + 0.05) }) {
            Int($0) % 2 == 0 ? V2(0.05, 0.05) : V2(0.95, 0.95)
        }
        for z in AutoZoom.plan(cursor: c, duration: 30, strength: .medium) { XCTAssertFalse(z.start < 15 && z.end > 15) }
    }

    func testTypingHoldsZoomOpen() {
        let c = track(30, presses: [(5, 5.1)]) { _ in V2(0.5, 0.5) }
        let quiet = AutoZoom.plan(cursor: c, duration: 30, strength: .medium)
        let typing = AutoZoom.plan(cursor: c, keys: stride(from: 6, to: 15, by: 0.3).map { $0 }, duration: 30, strength: .medium)
        XCTAssertLessThan(quiet[0].end, 8)
        XCTAssertGreaterThan(typing[0].end, 15)
        XCTAssertTrue(AutoZoom.plan(cursor: track(30) { _ in V2(0.5, 0.5) }, keys: [5, 6, 7], duration: 30, strength: .medium).isEmpty)
    }

    func testPlansAreSortedDisjointAndLongEnough() {
        for seed in 1...60 as ClosedRange<UInt64> {
            let zooms = AutoZoom.plan(cursor: fuzz(seed), duration: 25, strength: .medium)
            for z in zooms { XCTAssertTrue(z.start >= 0 && z.end <= 25 && z.end - z.start >= 2.4 - 1e-6) }
            for (a, b) in zip(zooms, zooms.dropFirst()) { XCTAssertLessThanOrEqual(a.end, b.start) }
        }
    }
}

final class EventTests: XCTestCase {
    func testRoundTripAndMapping() {
        let events: [EventLog.Event] = [
            .origin(100), .area(99, screen: Rect(x: -500, y: 100, w: 1000, h: 500), content: .unit),
            .move(100, V2(0, 350)), .down(101, V2(-250, 225)), .up(101.2, V2(-250, 225)),
            .down(102, V2(900, 900)), .up(102.1, V2(900, 900)), .key(103),
            .area(104, screen: Rect(x: 0, y: 0, w: 1000, h: 500), content: Rect(x: 0, y: 0, w: 0.5, h: 0.5)),
            .down(105, V2(500, 250)), .up(105.1, V2(500, 250)),
        ]
        let log = EventLog(text: events.map(\.line).joined(separator: "\n") + "\nmove 106 1")
        XCTAssertEqual(log, EventLog(events))
        // The click outside the area is dropped; the last one follows the moved, shrunk window.
        XCTAssertEqual(log.presses.map(\.point), [V2(0.25, 0.25), V2(0.25, 0.25)])
        XCTAssertEqual(log.presses[0].down, 1, accuracy: 1e-6)
        XCTAssertEqual(log.keys, [3])
    }

    func testCursorIsExactAtClicksAndDrags() {
        let path: (Double) -> V2 = { V2(0.5 + 0.4 * sin($0 * 6), 0.5 + 0.4 * cos($0 * 5)) }
        let c = track(6, presses: [(2, 3)], path)
        for t in stride(from: 2.0, through: 3, by: 0.01) {
            let p = c.sample(at: t)!.point
            XCTAssertEqual(p.x, path(t).x, accuracy: 1e-3)
            XCTAssertEqual(p.y, path(t).y, accuracy: 1e-3)
        }
        XCTAssertEqual(c.sample(at: 2.5)!.press, 1)
        XCTAssertEqual(c.sample(at: 5)!.press, 0)
    }

    /// Real cursor paths wobble and over-correct. What we draw shouldn't.
    func testWobbleIsSmoothedAway() {
        func wobble(_ t: Double) -> V2 { V2(0.2 + 0.05 * t + 0.02 * sin(t * 23), 0.5 + 0.02 * cos(t * 19)) }
        func force(_ p: (Double) -> V2) -> Double {
            stride(from: 1.5, to: 8.5, by: 0.02).map { t in
                let d = p(t - 0.03) + p(t + 0.03) - 2 * p(t)
                return (d * d).sum().squareRoot()
            }.max()!
        }
        let c = track(10, wobble)
        XCTAssertLessThan(force { c.sample(at: $0)!.point }, force(wobble) / 20)
        // No lag: the drawn cursor stays on the underlying line.
        XCTAssertEqual(c.sample(at: 5)!.point.x, 0.45, accuracy: 0.01)
    }

    func testOlderProjectKeepsItsSettings() throws {
        let old = #"{"created":1,"strength":"close","style":{"backdrop":"tide","frame":"wide"},"version":1,"zooms":[]}"#
        let p = try JSONDecoder().decode(Project.self, from: Data(old.utf8))
        XCTAssertEqual(p.version, 1); XCTAssertEqual(p.strength, .close)
        XCTAssertEqual(p.style.backdrop, .tide); XCTAssertEqual(p.style.frame, .wide)
        XCTAssertEqual(p.style.cursor, .dark); XCTAssertEqual(p.style.cursorSize, 1)
    }

    func testProjectRoundTrip() throws {
        var p = Project(created: Date(timeIntervalSince1970: 1), strength: .gentle)
        p.zooms = [ZoomSegment(start: 1, end: 5, scale: 1.3)]
        p.trim = Trim(start: 0, end: 9)
        XCTAssertEqual(try JSONDecoder().decode(Project.self, from: JSONEncoder().encode(p)), p)
    }
}
