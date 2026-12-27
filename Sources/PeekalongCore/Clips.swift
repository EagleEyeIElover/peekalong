import Foundation

/// A piece of the original recording, as it appears in the finished video.
public struct Clip: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    /// Where it starts and ends in the original recording.
    public var start: Double
    public var end: Double
    public var speed: Double
    public var isMuted: Bool

    public static let shortest = 0.1
    public static let speeds = [0.5, 0.75, 1, 1.25, 1.5, 2, 3, 4]

    public init(id: UUID = UUID(), start: Double, end: Double, speed: Double = 1, isMuted: Bool = false) {
        self.id = id
        self.start = start
        self.end = end
        self.speed = speed
        self.isMuted = isMuted
    }

    /// Time it takes to play.
    public var length: Double { max(0, end - start) / speed }

    public func duplicated() -> Clip {
        var c = self
        c.id = UUID()
        return c
    }
}

/// Converts between time in the finished video and time in the original recording.
public struct TimeMap: Equatable, Sendable {
    public let clips: [Clip]
    /// When each clip starts in the finished video, plus the total at the end.
    public let starts: [Double]

    public init(_ clips: [Clip]) {
        self.clips = clips
        starts = clips.reduce(into: [0]) { $0.append($0.last! + $1.length) }
    }

    public var duration: Double { starts.last ?? 0 }

    /// The clip playing at a time. At a cut, that is the clip after it.
    public func index(at t: Double) -> Int? {
        guard !clips.isEmpty else { return nil }
        var lo = 0, hi = clips.count
        while lo < hi { let m = (lo + hi) / 2; if starts[m] <= t { lo = m + 1 } else { hi = m } }
        return min(max(lo - 1, 0), clips.count - 1)
    }

    public func source(at t: Double) -> Double {
        guard let i = index(at: t) else { return 0 }
        let c = clips[i]
        return clamp(c.start + (t - starts[i]) * c.speed, c.start, c.end)
    }

    /// Where a stretch of the original appears, once per clip that includes it.
    public func spans(from start: Double, to end: Double) -> [(clip: Int, start: Double, end: Double)] {
        clips.indices.compactMap { i in
            let c = clips[i], a = max(start, c.start), b = min(end, c.end)
            guard b > a else { return nil }
            return (i, starts[i] + (a - c.start) / c.speed, starts[i] + (b - c.start) / c.speed)
        }
    }
}

extension [Clip] {
    /// Cuts the clip at a time in the finished video. Returns the new right-hand clip.
    @discardableResult
    public mutating func split(at t: Double) -> Clip.ID? {
        let map = TimeMap(self)
        guard let i = map.index(at: t) else { return nil }
        let middle = map.source(at: t)
        guard middle - self[i].start >= Clip.shortest, self[i].end - middle >= Clip.shortest else { return nil }
        var right = self[i].duplicated()
        right.start = middle
        self[i].end = middle
        insert(right, at: i + 1)
        return right.id
    }

    /// Moves a clip so it lands before whatever is now at `target`.
    public mutating func move(_ id: Clip.ID, to target: Int) {
        guard let i = firstIndex(where: { $0.id == id }) else { return }
        let c = remove(at: i)
        insert(c, at: Swift.min(Swift.max(0, target > i ? target - 1 : target), count))
    }

    /// Trims an edge, in original-recording time, without passing the other edge or the recording's ends.
    /// Moves one edge at a time.
    public mutating func trim(_ id: Clip.ID, start: Double? = nil, end: Double? = nil, duration: Double) {
        guard let i = firstIndex(where: { $0.id == id }) else { return }
        if let start {
            // Growing back over the clip before it takes that part from it, instead of playing it twice.
            let before = i > 0 && self[i - 1].end <= self[i].start + 1e-6 ? i - 1 : nil, low = before.map { self[$0].start } ?? 0
            self[i].start = clamp(start, low, self[i].end - Clip.shortest)
            if let before, self[before].end > self[i].start {
                self[before].end = self[i].start
                if self[before].end - low < Clip.shortest { self[i].start = low; remove(at: before) }
            }
            return
        }
        if let end {
            let next = i + 1 < count && self[i + 1].start >= self[i].end - 1e-6 ? i + 1 : nil, high = next.map { self[$0].end } ?? duration
            self[i].end = clamp(end, self[i].start + Clip.shortest, high)
            if let next, self[next].start < self[i].end {
                self[next].start = self[i].end
                if high - self[next].start < Clip.shortest { self[i].end = high; remove(at: next) }
            }
        }
    }

    /// The same video with needless cuts removed, for telling whether an edit changes what plays.
    public var joined: [Joined] {
        var out: [Joined] = []
        for c in self {
            if let last = out.last, last.end == c.start, last.speed == c.speed, last.isMuted == c.isMuted { out[out.count - 1].end = c.end }
            else { out.append(Joined(start: c.start, end: c.end, speed: c.speed, isMuted: c.isMuted)) }
        }
        return out
    }
    public struct Joined: Equatable, Sendable { public var start, end, speed: Double; public var isMuted: Bool }

    /// Usable clips only: in range, long enough and with a sensible speed.
    public func cleaned(duration: Double) -> [Clip] {
        compactMap { c in
            var c = c
            guard c.start.isFinite, c.end.isFinite, c.speed.isFinite else { return nil }
            c.start = clamp(c.start, 0, duration)
            c.end = clamp(c.end, 0, duration)
            c.speed = clamp(c.speed, 0.25, 8)
            return c.end - c.start >= Swift.min(Clip.shortest, duration) - 1e-6 ? c : nil
        }
    }
}
