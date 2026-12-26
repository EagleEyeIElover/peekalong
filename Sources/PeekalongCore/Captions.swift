import Foundation

public struct Word: Codable, Equatable, Sendable {
    public var text: String
    /// Times in the original recording.
    public var start, end: Double
    public init(_ text: String, start: Double, end: Double) { self.text = text; self.start = start; self.end = end }
}

/// One caption: a few words shown together.
public struct Caption: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var words: [Word]
    public init(id: UUID = UUID(), words: [Word]) { self.id = id; self.words = words }

    public var start: Double { words.first?.start ?? 0 }
    public var end: Double { words.last?.end ?? 0 }
    public var text: String { words.map(\.text).joined(separator: " ") }

    /// Groups recognised words into short lines, breaking at sentences and pauses.
    public static func lines(from words: [Word]) -> [Caption] {
        var out: [Caption] = [], line: [Word] = []
        func flush() { if !line.isEmpty { out.append(Caption(words: line)); line = [] } }
        for w in words where !w.text.isEmpty {
            if let last = line.last {
                let length = line.reduce(0) { $0 + $1.text.count + 1 } + w.text.count
                let sentenceEnded = ".?!".contains(last.text.last ?? " "), clauseEnded = ",;:".contains(last.text.last ?? " ")
                if w.start - last.end > 0.7 || sentenceEnded || length > 42 || line.count >= 8 || (clauseEnded && length > 24) { flush() }
            }
            line.append(w)
        }
        flush()
        // Linger a little, but never into the next line.
        for i in out.indices {
            let next = i + 1 < out.count ? out[i + 1].start : .infinity, last = out[i].words.count - 1
            out[i].words[last].end = max(out[i].words[last].end, min(out[i].end + 0.35, next))
        }
        return out
    }

    /// Replaces the wording. Unchanged word counts keep their timing; otherwise time is shared out by length.
    public mutating func setText(_ text: String) {
        let parts = text.split(whereSeparator: \.isWhitespace).map(String.init)
        guard !parts.isEmpty, !words.isEmpty else { return }
        if parts.count == words.count {
            for i in parts.indices { words[i].text = parts[i] }
            return
        }
        let total = Double(parts.reduce(0) { $0 + $1.count + 1 }), from = start, span = end - start
        var used = 0.0
        words = parts.map { p in
            let a = from + span * used / total
            used += Double(p.count + 1)
            return Word(p, start: a, end: from + span * used / total)
        }
    }
}

public enum CaptionStyle: String, Codable, CaseIterable, Sendable { case plain, plate, bold, paper }
public enum CaptionAnimation: String, Codable, CaseIterable, Sendable { case none, fade, rise, pop, highlight, type }
public enum CaptionPosition: String, Codable, CaseIterable, Sendable { case top, middle, bottom }

public struct CaptionLook: Codable, Equatable, Sendable {
    public var style = CaptionStyle.plate
    public var animation = CaptionAnimation.highlight
    public var position = CaptionPosition.bottom
    /// 1 is the normal size.
    public var size = 1.0
    public static let sizes = 0.6...2.0
    public init() {}
}

/// What happens to everything around the thing being shown, while zoomed in.
public enum Showcase: String, Codable, CaseIterable, Sendable { case off, blur, noise, dim }
