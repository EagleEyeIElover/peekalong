import Foundation
import simd

/// The cursor singling something out: circling it, going back and forth over it, underlining it or selecting it.
struct Gesture: Equatable, Sendable {
    var start, end: Double
    var low, high: V2
    var center: V2 { (low + high) / 2 }
    var size: Double { max(high.x - low.x, high.y - low.y) }

    /// Anything larger is just moving about the screen.
    static let largest = 0.4
    private static let smallest = 0.02
    /// One loop, or a few strokes, has to fit in this many seconds.
    private static let window = 3.0

    private func with(_ g: Gesture) -> Gesture {
        Gesture(start: min(start, g.start), end: max(end, g.end), low: simd_min(low, g.low), high: simd_max(high, g.high))
    }

    /// `path` is the real cursor movement, sampled every `dt` seconds. The result is in order and never overlaps.
    static func find(in path: [V2], presses: [Press], dt: Double) -> [Gesture] {
        guard path.count > 1 else { return [] }
        var found = strokes(path, dt) + underlines(path, dt)
        for p in presses where p.up - p.down >= 0.25 {
            let from = min(max(Int(p.down / dt), 0), path.count - 1), to = min(max(Int(p.up / dt), from), path.count - 1)
            let g = bounds(path[from...to], start: p.down, end: p.up)
            if g.size >= smallest, g.size <= largest { found.append(g) }
        }
        found.sort { $0.start < $1.start }
        let merged: [Gesture] = found.reduce(into: []) { out, g in
            guard let last = out.last, g.start < last.end + 0.3 else { return out.append(g) }
            let both = last.with(g)
            // Overlapping ones are the same gesture with a little of the arrival or departure, which is trimmed below.
            if both.size <= (g.start < last.end ? 1.4 : 1) * largest { out[out.count - 1] = both; return }
            // It moved on to something else, so the first ends where the second takes over.
            var next = g
            next.start = last.end
            if next.end - next.start > 0.3 { out.append(next) }
        }
        // Arriving and leaving are quick, so ignoring where the least time was spent finds the thing itself.
        return merged.reduce(into: []) { out, g in
            let from = min(max(Int(g.start / dt), 0), path.count - 1), to = min(max(Int(g.end / dt), from), path.count - 1)
            var g = g
            for axis in 0..<2 {
                let v = path[from...to].map { $0[axis] }.sorted(), cut = v.count / 12
                g.low[axis] = v[cut]
                g.high[axis] = v[v.count - 1 - cut]
            }
            // Count the whole time spent there, not only the part that settled it.
            let margin = V2(repeating: 0.02 + 0.1 * g.size), low = g.low - margin, high = g.high + margin
            func inside(_ p: V2) -> Bool { p.x >= low.x && p.y >= low.y && p.x <= high.x && p.y <= high.y }
            var i = from, j = to
            let first = max(from - Int(1.5 / dt), Int((out.last?.end ?? 0) / dt) + 1, 0), last = min(to + Int(0.5 / dt), path.count - 1)
            while i > first, inside(path[i - 1]) { i -= 1 }
            while j < last, inside(path[j + 1]) { j += 1 }
            g.start = min(g.start, Double(i) * dt)
            g.end = max(g.end, Double(j) * dt)
            out.append(g)
        }
    }

    private static func bounds(_ points: ArraySlice<V2>, start: Double, end: Double) -> Gesture {
        let first = points.first!
        return points.reduce(Gesture(start: start, end: end, low: first, high: first)) { g, p in
            var g = g
            g.low = simd_min(g.low, p)
            g.high = simd_max(g.high, p)
            return g
        }
    }

    /// Loops, and strokes that keep returning over the same place.
    private static func strokes(_ path: [V2], _ dt: Double) -> [Gesture] {
        // Evenly spaced points along the way, so slow and fast movement look alike and trembling disappears.
        let spacing = 0.006
        var nodes = [(t: 0.0, p: path[0])]
        for i in path.indices where simd_distance(path[i], nodes.last!.p) >= spacing { nodes.append((Double(i) * dt, path[i])) }
        guard nodes.count > 6 else { return [] }
        // How far each point turns, compared a few points apart. A reversal has no side, so it counts as none.
        var turned = [0.0], walked = [0.0]
        for i in 1..<nodes.count {
            walked.append(walked[i - 1] + simd_distance(nodes[i].p, nodes[i - 1].p))
            var turn = 0.0
            if i >= 2, i + 2 < nodes.count {
                let a = nodes[i].p - nodes[i - 2].p, b = nodes[i + 2].p - nodes[i].p
                turn = atan2(a.x * b.y - a.y * b.x, simd_dot(a, b)) / 2 // each bend is seen from two points
                if abs(turn) > 1.3 { turn = 0 }
            }
            turned.append(turned[i - 1] + turn)
        }
        func qualifies(_ i: Int, _ j: Int, _ g: Gesture) -> Bool {
            guard g.size >= smallest, g.end - g.start >= 0.35 else { return false }
            if abs(turned[j] - turned[i]) >= 0.85 * 2 * .pi, simd_distance(nodes[j].p, nodes[i].p) <= 0.5 * g.size { return true }
            return walked[j] - walked[i] >= 2.5 * g.size && passes(i, j, g) >= 3
        }
        /// How many times it crosses most of the area. Going somewhere and back makes two, which is ordinary.
        func passes(_ i: Int, _ j: Int, _ g: Gesture) -> Int {
            let axis = g.high.x - g.low.x >= g.high.y - g.low.y ? 0 : 1, enough = 0.65 * g.size
            var count = 0, extreme = nodes[i].p[axis], direction = 0.0
            var low = extreme, high = extreme
            for k in i...j {
                let v = nodes[k].p[axis]
                if direction == 0 {
                    low = min(low, v)
                    high = max(high, v)
                    guard high - low >= enough else { continue }
                    direction = v == high ? 1 : -1
                    extreme = v
                    count = 1
                } else if (v - extreme) * direction > 0 { extreme = v } else if abs(v - extreme) >= enough {
                    direction = -direction
                    extreme = v
                    count += 1
                }
            }
            return count
        }
        var out: [Gesture] = [], i = 0
        while i < nodes.count {
            var g = Gesture(start: nodes[i].t, end: nodes[i].t, low: nodes[i].p, high: nodes[i].p), end: Int?, j = i + 1
            while j < nodes.count, nodes[j].t - nodes[i].t <= window, nodes[j].t - nodes[j - 1].t < 0.4 { // a rest ends it
                g.low = simd_min(g.low, nodes[j].p)
                g.high = simd_max(g.high, nodes[j].p)
                g.end = nodes[j].t
                if g.size > largest { break }
                if qualifies(i, j, g) { end = j; break }
                j += 1
            }
            guard let end else { i += 1; continue }
            // Leave out the approach: start as late as still makes a whole loop or enough strokes.
            var best = g, tail = Gesture(start: nodes[end].t, end: nodes[end].t, low: nodes[end].p, high: nodes[end].p)
            for k in stride(from: end - 1, to: i, by: -1) {
                tail.low = simd_min(tail.low, nodes[k].p)
                tail.high = simd_max(tail.high, nodes[k].p)
                tail.start = nodes[k].t
                if qualifies(k, end, tail) { best = tail; break }
            }
            out.append(best)
            i += max(1, (end - i) / 6)
        }
        return out
    }

    /// A slow, level sweep, as when following a line of text.
    private static func underlines(_ path: [V2], _ dt: Double) -> [Gesture] {
        let w = Int(0.1 / dt)
        var out: [Gesture] = [], start: Int?, direction = 0.0
        for i in 0...path.count {
            var on = false, d = 0.0
            if i < path.count {
                let v = (path[min(i + w, path.count - 1)] - path[max(i - w, 0)]) / (2 * Double(w) * dt)
                d = v.x < 0 ? -1 : 1
                on = abs(v.x) > 0.03 && abs(v.x) < 0.35 && abs(v.y) < max(0.4 * abs(v.x), 0.05)
            }
            if on, let s = start, d == direction, abs(path[i].y - path[s].y) < 0.03 { continue }
            if let s = start {
                let g = bounds(path[s..<i], start: Double(s) * dt, end: Double(i) * dt)
                if g.end - g.start >= 0.9, g.size >= 0.06, g.size <= largest { out.append(g) }
            }
            start = on ? i : nil
            direction = d
        }
        return out
    }
}
