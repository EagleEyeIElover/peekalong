import Foundation

public enum AutoZoom {
    private typealias Span = (a: Double, b: Double)

    /// Plans zooms from clicks, typing that follows them, and the cursor working in one area.
    public static func plan(cursor: CursorTrack, keys: [Double] = [], duration: Double,
                            strength: ZoomStrength) -> [ZoomSegment] {
        guard strength != .off else { return [] }
        let cfg = strength.config, dt = CursorTrack.dt, c = cursor.clamped, presses = cursor.presses
        guard c.count > 1, duration >= cfg.minimumDuration else { return [] }

        func steps(_ s: Double) -> Int { Int((s / dt).rounded()) }
        func runs(atLeast length: Double, _ on: (Int) -> Bool) -> [Span] {
            var out: [Span] = [], start: Int?
            for i in 0...c.count {
                if i < c.count, on(i) { start = start ?? i }
                else if let s = start {
                    if Double(i - s) * dt >= length { out.append((Double(s) * dt, Double(i) * dt)) }
                    start = nil
                }
            }
            return out
        }

        var travelled = [0.0]
        for i in 1..<c.count {
            let d = c[i] - c[i - 1]
            travelled.append(travelled[i - 1] + (d * d).sum().squareRoot())
        }
        let second = steps(1), near = extent(c, second), wide = extent(c, steps(1.25))

        // A click in the last moments is usually someone going to stop the recording.
        var spans: [Span] = presses.filter { $0.down < duration - 0.5 }
            .map { ($0.down - cfg.lead, $0.up + cfg.hold + cfg.transition) }
        // Moving about within a small area. A parked cursor covers no distance, so it doesn't count.
        spans += runs(atLeast: 1.5) {
            near[$0] <= 0.15 && travelled[min($0 + second, c.count - 1)] - travelled[max($0 - second, 0)] >= 0.02
        }.map { ($0.a, $0.b + 1 + cfg.transition) }
        spans = spans.map { s in
            let a = max(0, s.a)
            return (a, max(s.b, a + cfg.minimumDuration))
        }.sorted { $0.a < $1.a }

        // Typing keeps a zoom open but never starts one: the text may be far from the cursor.
        let keys = keys.sorted()
        spans = spans.map { s in
            var s = s
            for k in keys where k >= s.a && k <= s.b { s.b = max(s.b, k + cfg.hold + cfg.transition) }
            return s
        }

        var merged: [Span] = []
        for s in spans {
            if let last = merged.last, s.a - last.b <= 1 { merged[merged.count - 1].b = max(last.b, s.b) }
            else { merged.append(s) }
        }

        // Stay out while the cursor keeps crossing the screen, but never cut a drag in half.
        for var b in runs(atLeast: 3.5, { wide[$0] > 0.6 }) {
            for p in presses where p.up > b.a && p.down < b.b { b = (min(b.a, p.down), max(b.b, p.up)) }
            merged = merged.flatMap { s -> [Span] in
                b.b <= s.a || b.a >= s.b ? [s] : [(s.a, min(s.b, b.a)), (max(s.a, b.b), s.b)]
            }
        }
        return merged.map { ($0.a, min($0.b, duration)) }
            .filter { $0.1 - $0.0 >= cfg.minimumDuration - 1e-9 }
            .map { ZoomSegment(start: $0.0, end: $0.1, scale: cfg.scale) }
    }
}
