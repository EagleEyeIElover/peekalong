import Foundation

/// The cursor as drawn: smoothed in motion, exact around clicks and drags.
public struct CursorTrack: Sendable {
    public static let dt = 1.0 / 120
    /// Half-width of the smoothing window, in seconds.
    static let window = 0.7
    /// Movements smaller than this fraction of the screen are ignored.
    static let tremor = 0.003
    /// Time taken to ease into and out of a click's exact position.
    static let blend = 0.45

    public struct Sample: Sendable {
        public var point: V2
        /// 0 hidden, 1 visible.
        public var opacity: Double
        /// 0 released, 1 pressed.
        public var press: Double
    }

    /// Positions, 0...1 when over the recording.
    let points: [V2]
    /// Closer to the real movement, for telling when the cursor truly stopped. Never drawn.
    let actual: [V2]
    let presses: [Press]
    /// Where the cursor is singling something out.
    let gestures: [Gesture]

    public init(log: EventLog, duration: Double) {
        let count = duration > 0 && duration.isFinite ? Int(duration / Self.dt) + 1 : 0
        let raw = log.resampled(count: count, dt: Self.dt)
        let presses = log.presses
        self.presses = presses
        guard !raw.isEmpty else { points = []; actual = []; gestures = []; return }

        // People move in corrections, loops and tremors that nobody means to show. Drop movements too small to
        // see, then average over a wide window, equally ahead and behind so the cursor never trails.
        var held = raw[0]
        let steady = raw.map { p -> V2 in
            let d = p - held, distance = (d * d).sum().squareRoot()
            if distance > Self.tremor { held = p - d * (Self.tremor / distance) }
            return held
        }
        let radius = Int((Self.window / 4 / Self.dt).rounded())
        let sx = smooth(steady.map(\.x), radius), sy = smooth(steady.map(\.y), radius)

        actual = zip(smooth(raw.map(\.x), 3), smooth(raw.map(\.y), 3)).map { V2(clamp($0, 0, 1), clamp($1, 0, 1)) }
        gestures = Gesture.find(in: actual, presses: presses, dt: Self.dt)

        // Clicks and drags must land where they really did, so ease back to the true path around them.
        var exact = Array(repeating: 0.0, count: raw.count)
        for p in presses {
            let from = max(0, Int((p.down - Self.blend) / Self.dt)), to = min(raw.count - 1, Int((p.up + Self.blend) / Self.dt) + 1)
            guard from <= to else { continue }
            for i in from...to {
                let t = Double(i) * Self.dt
                // Whole grid cells touching the press are exact, so interpolation is too.
                let u = clamp(1 - (max(p.down - t, t - p.up, 0) - Self.dt) / Self.blend, 0, 1)
                exact[i] = max(exact[i], u * u * u * (u * (6 * u - 15) + 10))
            }
        }
        points = raw.indices.map { i in
            let s = V2(sx[i], sy[i])
            return s + (raw[i] - s) * exact[i]
        }
    }

    /// Where the cursor circles, underlines or selects something, for inspecting a recording.
    public var gestureTimes: [(start: Double, end: Double, center: V2)] { gestures.map { ($0.start, $0.end, $0.center) } }

    /// Positions limited to the recording, for the camera.
    var clamped: [V2] { points.map { V2(clamp($0.x, 0, 1), clamp($0.y, 0, 1)) } }

    public func sample(at t: Double) -> Sample? {
        guard let last = points.indices.last, t.isFinite else { return nil }
        let u = clamp(t / Self.dt, 0, Double(last)), i = Int(u), j = min(i + 1, last)
        let p = points[i] + (points[j] - points[i]) * (u - Double(i))
        // Fade over a short distance outside the edge instead of popping.
        let outside = max(-p.x, p.x - 1, -p.y, p.y - 1, 0)
        return Sample(point: p, opacity: clamp(1 - outside / 0.01, 0, 1), press: pressAmount(at: t))
    }

    private func pressAmount(at t: Double) -> Double {
        var lo = 0, hi = presses.count
        while lo < hi { let m = (lo + hi) / 2; if presses[m].down <= t + 0.08 { lo = m + 1 } else { hi = m } }
        guard lo > 0 else { return 0 }
        let p = presses[lo - 1]
        let u = clamp(1 - max((p.down - t) / 0.08, (t - max(p.up, p.down + 0.06)) / 0.18, 0), 0, 1)
        return u * u * (3 - 2 * u)
    }
}
