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
/// Every anchor is in bounds at every scale, so the moving camera never needs clamping.
///
/// The view follows the cursor lazily: it rests while the cursor stays near the middle and otherwise
/// centres on where the cursor settles next. While the cursor circles, underlines or selects something, the
/// view rests on that thing instead of chasing the cursor around it. Smoothing looks equally far ahead and behind, so a pan is centred on the movement that
/// caused it instead of trailing it. If a jump is still too long for the view to hold the cursor, the zoom
/// eases out just enough to catch it.
public struct CameraTrack: Sendable {
    private let dt = CursorTrack.dt
    private var logScale: [Double]
    private var anchor: [[Double]]
    /// What the camera is looking at, which near an edge isn't the middle of the view.
    private var target: [[Double]]
    /// How far showcase mode has faded in, 0...1.
    private var spotlight: [Double]

    public init(cursor: CursorTrack, zooms: [ZoomSegment], strength: ZoomStrength) {
        self.init(cursor: cursor.clamped, gestures: cursor.gestures, zooms: zooms, config: strength.config)
    }

    init(cursor c: [V2], gestures: [Gesture], zooms: [ZoomSegment], config cfg: ZoomConfig) {
        let n = c.count
        logScale = Array(repeating: 0, count: n)
        anchor = Array(repeating: Array(repeating: 0.5, count: n), count: 2)
        target = anchor
        spotlight = logScale
        guard n > 1, !zooms.isEmpty else { return }
        let dt = self.dt
        let zoomRadius = max(1, Int((cfg.transition / 8 / dt).rounded())), zoomWindow = 4 * zoomRadius
        let panRadius = max(1, Int((cfg.panWindow / 4 / dt).rounded()))

        var nominal = Array(repeating: 1.0, count: n), fixed = [V2?](repeating: nil, count: n), shows = Array(repeating: false, count: n)
        for z in zooms where z.start.isFinite && z.end.isFinite && z.scale > 1 {
            let from = Int((clamp(z.start / dt, 0, Double(n))).rounded(.up)), to = Int(clamp(z.end / dt, -1, Double(n - 1)))
            guard from <= to else { continue }
            for i in from...to { nominal[i] = z.scale; fixed[i] = z.point; shows[i] = z.showcase != false }
        }

        // What the cursor is singling out at each moment, starting early enough to have arrived.
        var singled = [V2?](repeating: nil, count: n)
        for g in gestures {
            let from = max(0, Int((g.start - cfg.lead) / dt)), to = min(n - 1, Int((g.end + 0.4) / dt)) // the pan away starts early, so wait
            guard from <= to else { continue }
            for i in from...to where singled[i] == nil || Double(i) * dt >= g.start { singled[i] = g.center }
        }

        // Pan
        var runs: [ClosedRange<Int>] = [], start: Int?
        for i in 0...n {
            if i < n, nominal[i] > 1 { start = start ?? i } else if let s = start { runs.append(s...(i - 1)); start = nil }
        }
        guard !runs.isEmpty else { return }
        for axis in 0..<2 {
            var path = Array(repeating: 0.5, count: n), looks = path
            for (r, run) in runs.enumerated() {
                // Go in on where the cursor will be on arrival. After that, once it strays too far, centre on
                // where it is about to settle. The delay puts the pan alongside the movement, not before it.
                let arrival = min(run.lowerBound + Int(cfg.lead / dt), run.upperBound), delay = Int(cfg.panDelay / dt)
                func settling(_ i: Int) -> Double {
                    let from = min(i + Int(0.25 / dt), n - 1), to = min(i + Int(0.7 / dt), n - 1)
                    return c[from...to].reduce(0) { $0 + $1[axis] } / Double(to - from + 1)
                }
                var target = singled[arrival]?[axis] ?? settling(arrival), wasFixed = false
                for i in run {
                    let k = 1 / nominal[i], now = i - delay
                    if let p = fixed[i] { target = p[axis]; wasFixed = true }
                    else if let p = singled[i] { target = p[axis]; wasFixed = false }
                    else if wasFixed || (now >= arrival && abs(c[now][axis] - target) > cfg.slack * k) { target = settling(max(now, arrival)); wasFixed = false }
                    looks[i] = target
                    path[i] = clamp((target - 0.5 * k) / (1 - k), 0, 1)
                }
                // Between zooms everything is visible, so the anchor can move unseen halfway through the gap.
                let before = r == 0 ? 0 : (runs[r - 1].upperBound + run.lowerBound) / 2
                let after = r == runs.count - 1 ? n : (run.upperBound + runs[r + 1].lowerBound) / 2
                for i in before..<max(before, run.lowerBound) { path[i] = path[run.lowerBound]; looks[i] = looks[run.lowerBound] }
                for i in min(run.upperBound + 1, after)..<after { path[i] = path[run.upperBound]; looks[i] = looks[run.upperBound] }
            }
            anchor[axis] = smooth(path, panRadius).map { clamp($0, 0, 1) }
            target[axis] = smooth(looks, panRadius)
        }

        // Scale, limited so the cursor stays in view. A smaller scale at the same anchor shows everything the
        // larger one did, so tightening and then smoothing the limit still respects it.
        //
        // The very edge only fits once a pan has fully arrived, so it counts as slightly inside. And a cursor out
        // of view for an instant mid-flick is less distracting than the zoom pumping, so short losses don't count.
        let needed = (0..<n).map { i -> Double in
            var size = 0.0
            if fixed[i] != nil { return 0 } // a chosen place matters more than the cursor
            for axis in 0..<2 {
                let a = anchor[axis][i], x = clamp(c[i][axis], cfg.edge, 1 - cfg.edge)
                if x < a { size = max(size, (a - x) / a) } else if x > a { size = max(size, (x - a) / (1 - a)) }
            }
            return size
        }
        let forgiven = sliding(needed, Int(cfg.blink / dt), <)
        var cap = nominal.indices.map { max(0, min(log(nominal[$0]), -log(max(forgiven[$0], 1e-6)))) }
        cap[0] = 0
        cap[n - 1] = 0
        logScale = smooth(sliding(cap, zoomWindow, <), zoomRadius).map { max(0, $0) }
        spotlight = smooth((0..<n).map { shows[$0] ? min(1, logScale[$0] / log(nominal[$0])) : 0 }, zoomRadius / 2)
    }

    /// The point being shown, in recording coordinates, and how strongly to single it out.
    public func spotlight(at t: Double) -> (point: V2, amount: Double) {
        guard let last = logScale.indices.last, t.isFinite else { return (V2(0.5, 0.5), 0) }
        let u = clamp(t / dt, 0, Double(last)), i = Int(u), j = min(i + 1, last), f = u - Double(i)
        func at(_ v: [Double]) -> Double { v[i] + (v[j] - v[i]) * f }
        return (V2(at(target[0]), at(target[1])), clamp(at(spotlight), 0, 1))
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
