import Foundation

public enum AutoZoom {
    /// A reason to zoom in.
    private struct Moment {
        var start, end: Double
        /// When it matters most to be zoomed in.
        var focus: Double
        var point: V2
        /// Clicks are deliberate, so they always earn a zoom. Pauses only do when there is room for one.
        var isClick: Bool
        /// Circling, underlining or selecting. Deliberate too, but it can't keep the view in for as long as clicks can.
        var isGesture = false
    }

    /// Plans short zooms: in as the cursor arrives somewhere, clicks or singles something out, out again once it has stopped.
    ///
    /// Travelling never zooms by itself. Typing after a click keeps the view in, because the cursor is
    /// parked while the interesting part happens.
    public static func plan(cursor: CursorTrack, keys: [Double] = [], duration: Double,
                            strength: ZoomStrength) -> [ZoomSegment] {
        guard strength != .off else { return [] }
        let cfg = strength.config, dt = CursorTrack.dt, c = cursor.actual
        guard c.count > 1, duration >= cfg.minimumDuration else { return [] }

        func steps(_ s: Double) -> Int { Int((s / dt).rounded()) }
        func runs(atLeast length: Double, _ on: (Int) -> Bool) -> [Range<Int>] {
            var out: [Range<Int>] = [], start: Int?
            for i in 0...c.count {
                if i < c.count, on(i) { start = start ?? i }
                else if let s = start {
                    if Double(i - s) * dt >= length { out.append(s..<i) }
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
        let w = steps(0.15)
        let speed = c.indices.map { i -> Double in
            let a = max(i - w, 0), b = min(i + w, c.count - 1)
            return (travelled[b] - travelled[a]) / (Double(max(b - a, 1)) * dt)
        }

        var moments: [Moment] = []
        // Coming to a stop after actually going somewhere.
        var left = 0
        for stop in runs(atLeast: 0.35, { speed[$0] < 0.06 }) {
            defer { left = stop.upperBound - 1 }
            guard stop.lowerBound > 0, travelled[stop.lowerBound] - travelled[left] > 0.08 else { continue }
            let t = Double(stop.lowerBound) * dt
            moments.append(Moment(start: t - cfg.transition * 0.6, end: t + cfg.hold + cfg.transition, focus: t, point: c[stop.lowerBound], isClick: false))
        }
        // Moving about within one small area, such as pointing something out.
        let area = extent(c, steps(0.75))
        for work in runs(atLeast: 1.2, { speed[$0] >= 0.06 && area[$0] <= 0.16 }) {
            let a = Double(work.lowerBound) * dt, b = Double(work.upperBound) * dt
            moments.append(Moment(start: a - cfg.transition * 0.6, end: b + cfg.hold + cfg.transition, focus: b,
                                  point: c[(work.lowerBound + work.upperBound) / 2], isClick: false))
        }
        // Circling, underlining or selecting something.
        for g in cursor.gestures where g.start < duration - 0.5 {
            moments.append(Moment(start: g.start - cfg.transition * 0.6, end: g.end + cfg.hold / 2 + cfg.transition, focus: g.end,
                                  point: g.center, isClick: false, isGesture: true))
        }
        // A click in the last moments is usually someone going to stop the recording.
        let keys = keys.sorted()
        for p in cursor.presses where p.down < duration - 0.5 {
            var end = p.up + cfg.hold + cfg.transition, focus = p.up
            for k in keys where k >= p.down && k <= end { end = max(end, k + cfg.hold + cfg.transition); focus = k }
            moments.append(Moment(start: p.down - cfg.lead, end: end, focus: focus, point: p.point, isClick: true))
        }
        moments.sort { $0.start < $1.start }

        var zooms: [Moment] = []
        for var m in moments {
            m.start = max(m.start, 0.5) // open on the whole screen, so viewers know where they are
            m.end = min(m.end, duration, m.isClick ? .infinity : m.start + cfg.longest)
            guard var last = zooms.last else { zooms.append(m); continue }
            let gap = m.start - last.end, d = m.point - last.point
            let isNear = (d * d).sum().squareRoot() < 0.22
            if gap >= cfg.rest {
                zooms.append(m)
            } else if m.isClick, last.isClick, !isNear, m.focus - last.focus >= 2 * cfg.transition + 1.4 {
                // Far apart but with time to spare: go wide for the trip instead of sweeping across zoomed in.
                let middle = (last.focus + m.focus) / 2
                last.end = middle - 0.05
                zooms[zooms.count - 1] = last
                m.start = middle + 0.05
                zooms.append(m)
            } else if m.isClick || ((m.isGesture || isNear && gap < 0.4) && max(last.end, m.end) - last.start < cfg.longest) {
                // Too soon to go out and back in, so stay and pan.
                last.end = max(last.end, m.end)
                last.point = m.point
                last.focus = max(last.focus, m.focus)
                last.isClick = last.isClick || m.isClick
                zooms[zooms.count - 1] = last
            } else if m.isGesture, m.focus - last.end > cfg.rest + cfg.transition {
                // Been in for long enough. Look at the whole screen first, then come back for this.
                m.start = last.end + cfg.rest
                zooms.append(m)
            } // otherwise it's a pause on the way to somewhere; let it pass
        }
        // Rushing back and forth across the whole screen would sweep the view about, so stay out of it.
        // Never cut a drag in half.
        let wide = extent(c, steps(0.6))
        for rush in runs(atLeast: 4, { wide[$0] > 0.75 }) {
            var a = Double(rush.lowerBound) * dt, b = Double(rush.upperBound) * dt
            for p in cursor.presses where p.up > a && p.down < b { a = min(a, p.down); b = max(b, p.up) }
            zooms = zooms.flatMap { z -> [Moment] in
                if b <= z.start || a >= z.end { return [z] }
                var before = z, after = z
                before.end = min(z.end, a)
                after.start = max(z.start, b)
                return [before, after]
            }
        }
        return zooms.filter { $0.end - $0.start >= cfg.minimumDuration - 1e-9 }
            .map { ZoomSegment(start: $0.start, end: $0.end, scale: cfg.scale) }
    }
}
