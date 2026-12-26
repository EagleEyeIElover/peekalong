import Foundation

public struct Rect: Equatable, Sendable {
    public var x, y, w, h: Double
    public init(x: Double, y: Double, w: Double, h: Double) { self.x = x; self.y = y; self.w = w; self.h = h }
    public static let unit = Rect(x: 0, y: 0, w: 1, h: 1)
}

public struct Press: Equatable, Sendable {
    public var down, up: Double
    /// Position in the recording, 0...1 from the top left.
    public var point: V2
    public init(down: Double, up: Double, point: V2) { self.down = down; self.up = up; self.point = point }
}

/// A line-based event log. Lines are appended during recording, so a log cut short by a crash still loads.
///
///     origin <t>                     host time of the first video frame
///     area <t> <x y w h> <x y w h>   recorded area on screen, then where it sits in the frame (0...1)
///     move|down|up <t> <x> <y>       cursor, in global screen points from the top left
///     key <t>                        a key was pressed (never which one)
public struct EventLog: Equatable, Sendable {
    public enum Event: Equatable, Sendable {
        case origin(Double)
        case area(Double, screen: Rect, content: Rect)
        case move(Double, V2)
        case down(Double, V2)
        case up(Double, V2)
        case key(Double)

        public var line: String {
            func f(_ v: Double, _ digits: Int = 2) -> String {
                String(format: "%.\(digits)f", locale: Locale(identifier: "en_US_POSIX"), v)
            }
            func r(_ r: Rect, _ d: Int) -> String { "\(f(r.x, d)) \(f(r.y, d)) \(f(r.w, d)) \(f(r.h, d))" }
            switch self {
            case .origin(let t): return "origin \(f(t, 5))"
            case .area(let t, let s, let c): return "area \(f(t, 5)) \(r(s, 2)) \(r(c, 6))"
            case .move(let t, let p): return "move \(f(t, 5)) \(f(p.x)) \(f(p.y))"
            case .down(let t, let p): return "down \(f(t, 5)) \(f(p.x)) \(f(p.y))"
            case .up(let t, let p): return "up \(f(t, 5)) \(f(p.x)) \(f(p.y))"
            case .key(let t): return "key \(f(t, 5))"
            }
        }

        init?(line: Substring) {
            let parts = line.split(separator: " ")
            let n = parts.dropFirst().compactMap { Double($0) }
            guard let kind = parts.first, n.count == parts.count - 1, n.allSatisfy(\.isFinite) else { return nil }
            switch (kind, n.count) {
            case ("origin", 1): self = .origin(n[0])
            case ("area", 9):
                self = .area(n[0], screen: Rect(x: n[1], y: n[2], w: n[3], h: n[4]),
                             content: Rect(x: n[5], y: n[6], w: n[7], h: n[8]))
            case ("move", 3): self = .move(n[0], V2(n[1], n[2]))
            case ("down", 3): self = .down(n[0], V2(n[1], n[2]))
            case ("up", 3): self = .up(n[0], V2(n[1], n[2]))
            case ("key", 1): self = .key(n[0])
            default: return nil
            }
        }
    }

    struct Area: Equatable, Sendable { var t: Double; var screen, content: Rect }

    var areas: [Area] = []
    var moves: [(t: Double, p: V2)] = []
    /// Presses with positions still in screen points.
    var rawPresses: [Press] = []
    public private(set) var keys: [Double] = []

    public static func == (a: EventLog, b: EventLog) -> Bool {
        a.areas == b.areas && a.rawPresses == b.rawPresses && a.keys == b.keys
            && a.moves.elementsEqual(b.moves) { $0.t == $1.t && $0.p == $1.p }
    }

    public init(text: String) {
        self.init(text.split(separator: "\n").compactMap(Event.init(line:)))
    }

    public init(_ events: [Event]) {
        let origin = events.lazy.compactMap { if case .origin(let t) = $0 { t } else { nil } }.first ?? 0
        var open: Press?
        // Clicks come from another thread than positions, so order by time first.
        let ordered = events.enumerated().sorted {
            ($0.element.time, $0.offset) < ($1.element.time, $1.offset)
        }.map(\.element)
        for event in ordered {
            switch event {
            case .origin: break
            case .area(let t, let s, let c): areas.append(Area(t: t - origin, screen: s, content: c))
            case .move(let t, let p): moves.append((t - origin, p))
            case .key(let t): keys.append(t - origin)
            case .down(let t, let p):
                moves.append((t - origin, p))
                if let press = open { rawPresses.append(press) }
                open = Press(down: t - origin, up: t - origin, point: p)
            case .up(let t, let p):
                moves.append((t - origin, p))
                if var press = open { press.up = t - origin; rawPresses.append(press); open = nil }
            }
        }
        if let press = open { rawPresses.append(press) }
    }

    func normalise(_ p: V2, at t: Double) -> V2 {
        guard !areas.isEmpty else { return p }
        var lo = 0, hi = areas.count
        while lo < hi { let m = (lo + hi) / 2; if areas[m].t <= t { lo = m + 1 } else { hi = m } }
        let a = areas[max(0, lo - 1)]
        guard a.screen.w > 0, a.screen.h > 0 else { return V2(0.5, 0.5) }
        return V2(a.content.x + (p.x - a.screen.x) / a.screen.w * a.content.w,
                  a.content.y + (p.y - a.screen.y) / a.screen.h * a.content.h)
    }

    /// Presses that landed inside the recorded area.
    public var presses: [Press] {
        rawPresses.compactMap {
            let p = normalise($0.point, at: $0.down)
            guard p.isInUnitSquare else { return nil }
            return Press(down: $0.down, up: $0.up, point: p)
        }
    }

    /// Cursor position on an even time grid, before smoothing.
    func resampled(count: Int, dt: Double) -> [V2] {
        guard !moves.isEmpty else { return [] }
        var out: [V2] = []
        out.reserveCapacity(count)
        var i = 0
        for k in 0..<count {
            let t = Double(k) * dt
            while i + 1 < moves.count, moves[i + 1].t <= t { i += 1 }
            var p = moves[i].p
            if i + 1 < moves.count, t > moves[i].t {
                let a = moves[i], b = moves[i + 1]
                p = a.p + (b.p - a.p) * ((t - a.t) / max(b.t - a.t, 1e-9))
            }
            out.append(normalise(p, at: t))
        }
        return out
    }
}

extension EventLog.Event {
    var time: Double {
        switch self {
        case .origin(let t), .key(let t), .area(let t, _, _), .move(let t, _), .down(let t, _), .up(let t, _): t
        }
    }
}

extension V2 {
    var isInUnitSquare: Bool { x >= 0 && x <= 1 && y >= 0 && y <= 1 }
}
