import Foundation

public enum AutoZoom {
    private typealias Span = (a: Double, b: Double)

    /// Plans zooms around attention: places where the cursor settles after moving, clicks, or keeps working.
    ///
    /// The view goes in as the cursor arrives, stays in while it hops between nearby moments of attention
    /// (the camera pans instead), and comes out once nothing has happened for a while.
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

        // Settled: staying within a small area, as opposed to travelling somewhere.
        let near = 0.25, nearSteps = steps(near), area = extent(c, nearSteps)
        // Time since the cursor last did something. Before the first movement there is nothing to look at.
        var idle = Array(repeating: Double.infinity, count: c.count), since = Double.infinity
        for i in c.indices {
            let moved = travelled[min(i + nearSteps, c.count - 1)] - travelled[max(i - nearSteps, 0)]
            since = moved > 0.01 ? 0 : since + dt
            idle[i] = since
        }
        var spans: [Span] = runs(atLeast: 0.25) { area[$0] <= 0.12 && idle[$0] <= cfg.hold }
            .map { ($0.a - near - cfg.transition / 2, $0.b + cfg.transition) }

        // A click in the last moments is usually someone going to stop the recording.
        spans += presses.filter { $0.down < duration - 0.5 }
            .map { ($0.down - cfg.lead, $0.up + cfg.hold + cfg.transition) }
        spans.sort { $0.a < $1.a }

        // Typing keeps a zoom open but never starts one: the text may be far from the cursor.
        let keys = keys.sorted()
        spans = spans.map { s in
            var s = s
            for k in keys where k >= s.a && k <= s.b { s.b = max(s.b, k + cfg.hold + cfg.transition) }
            return s
        }

        // Going out and straight back in is the most tiring thing a camera can do, so bridge short gaps.
        var merged: [Span] = []
        for s in spans {
            if let last = merged.last, s.a - last.b <= 1.5 { merged[merged.count - 1].b = max(last.b, s.b) }
            else { merged.append(s) }
        }

        // Stay out while the cursor keeps rushing across the whole screen without stopping for about a second,
        // but never cut a drag in half.
        let wide = extent(c, steps(0.6))
        for var b in runs(atLeast: 4, { wide[$0] > 0.75 }) {
            for p in presses where p.up > b.a && p.down < b.b { b = (min(b.a, p.down), max(b.b, p.up)) }
            merged = merged.flatMap { s -> [Span] in
                b.b <= s.a || b.a >= s.b ? [s] : [(s.a, min(s.b, b.a)), (max(s.a, b.b), s.b)]
            }
        }
        // Open on the whole screen for a moment, so viewers know where they are.
        return merged.map { (max($0.a, 0.5), min($0.b, duration)) }
            .filter { $0.1 - $0.0 >= cfg.minimumDuration - 1e-9 }
            .map { ZoomSegment(start: $0.0, end: $0.1, scale: cfg.scale) }
    }
}
