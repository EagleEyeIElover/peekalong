import Foundation

/// The visible part of the recording at one moment. Units are 0...1 from the top left.
public struct Viewport: Equatable, Sendable {
    public var center: V2
    public var scale: Double
    public static let full = Viewport(center: V2(0.5, 0.5), scale: 1)

    public var origin: V2 { center - V2(repeating: 0.5 / scale) }
    public var size: Double { 1 / scale }
}

/// The whole camera path, computed up front.
///
/// Position is stored per axis as an anchor `a` in 0...1, where the view's centre is `0.5/s + (1 - 1/s)·a`.
/// Every anchor is in bounds at every scale, so the moving camera never needs clamping. Limits are
/// tightened over a window and the path smoothed with a kernel of the same width, so the smoothed path
/// still meets the original limits: the cursor cannot leave the view.
public struct CameraTrack: Sendable {
    private let dt = CursorTrack.dt
    private var logScale: [Double]
    private var anchor: [[Double]]

    public init(cursor: CursorTrack, zooms: [ZoomSegment], strength: ZoomStrength) {
        self.init(cursor: cursor.clamped, zooms: zooms, config: strength.config)
    }

    init(cursor c: [V2], zooms: [ZoomSegment], config cfg: ZoomConfig) {
        let n = c.count
        logScale = Array(repeating: 0, count: n)
        anchor = Array(repeating: Array(repeating: 0.5, count: n), count: 2)
        guard n > 1, !zooms.isEmpty else { return }
        let dt = self.dt
        let zoomRadius = max(1, Int((cfg.transition / 8 / dt).rounded())), zoomWindow = 4 * zoomRadius
        let panRadius = max(1, Int((cfg.panWindow / 4 / dt).rounded())), panWindow = 4 * panRadius

        // Scale. The ceiling drops when the cursor moves too fast for the view to keep up.
        let ceiling = sliding(extent(c, panWindow).map { -log(max($0, 1e-6)) / cfg.deadZone }, panWindow, <)
        var cap = logScale, active = Array(repeating: false, count: n)
        for z in zooms where z.start.isFinite && z.end.isFinite && z.scale > 1 {
            let from = Int((clamp(z.start / dt, 0, Double(n))).rounded(.up)), to = Int(clamp(z.end / dt, -1, Double(n - 1)))
            guard from <= to else { continue }
            for i in from...to {
                cap[i] = max(0, min(log(z.scale), ceiling[i]))
                active[i] = true
            }
        }
        cap[0] = 0
        cap[n - 1] = 0
        logScale = smooth(sliding(cap, zoomWindow, <), zoomRadius).map { max(0, $0) }

        // Pan, one pass per run of touching zooms.
        var start = 0
        while start < n {
            guard active[start] else { start += 1; continue }
            var end = start
            while end + 1 < n, active[end + 1] { end += 1 }
            for axis in 0..<2 {
                var lo: [Double] = [], hi: [Double] = []
                for i in start...end {
                    let k = exp(-cfg.deadZone * logScale[i]), x = c[i][axis]
                    if 1 - k < 1e-9 { lo.append(0); hi.append(1) } else {
                        lo.append(clamp((x - k) / (1 - k), 0, 1))
                        hi.append(clamp(x / (1 - k), 0, 1))
                    }
                }
                let low = sliding(lo, panWindow, >), high = sliding(hi, panWindow, <)
                var a = Double.nan, path: [Double] = []
                for j in low.indices {
                    if low[j] > high[j] { a = (low[j] + high[j]) / 2 }
                    else if !(a >= low[j] && a <= high[j]) { // also true for the initial NaN
                        // Hold still until the limits force a move, then aim for where the cursor is going.
                        let from = min(start + j + (j == 0 ? Int(cfg.lead / dt) : 0), n - 1)
                        let to = min(from + Int(1 / dt), n - 1)
                        let mean = c[from...to].reduce(0) { $0 + $1[axis] } / Double(to - from + 1)
                        let scale = max(exp(cap[from]), 1.01)
                        a = clamp((mean - 0.5 / scale) / (1 - 1 / scale), low[j], high[j])
                    }
                    path.append(a)
                }
                for (j, v) in smooth(path, panRadius).enumerated() { anchor[axis][start + j] = clamp(v, 0, 1) }
            }
            start = end + 1
        }
    }

    /// A pure function of time, so scrubbing and any export frame rate agree.
    public func viewport(at t: Double) -> Viewport {
        guard let last = logScale.indices.last, t.isFinite else { return .full }
        let u = clamp(t / dt, 0, Double(last)), i = Int(u), j = min(i + 1, last), f = u - Double(i)
        func at(_ v: [Double]) -> Double { v[i] + (v[j] - v[i]) * f }
        let s = exp(at(logScale)), k = 1 / s
        return Viewport(center: V2(0.5 * k + (1 - k) * at(anchor[0]), 0.5 * k + (1 - k) * at(anchor[1])), scale: s)
    }
}
