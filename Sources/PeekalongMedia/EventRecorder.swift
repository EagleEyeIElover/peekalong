import AppKit
import CoreMedia
import PeekalongCore

/// Appends cursor, click and key-press times to a log file as they happen.
final class EventRecorder: @unchecked Sendable {
    enum Area { case fixed(CGRect), window(CGWindowID) }

    private let queue = DispatchQueue(label: "peekalong.events", qos: .userInteractive)
    private let file: FileHandle
    private let area: Area
    private var timer: DispatchSourceTimer?
    private var monitor: Any?
    private var tick = 0
    private var last: CGPoint?
    private var skipped: Double?
    private var keyCount: UInt32 = 0
    private var screen: Rect?
    private var content = Rect.unit
    private var pending = ""

    init(url: URL, area: Area) throws {
        try Data().write(to: url)
        file = try FileHandle(forWritingTo: url)
        self.area = area
    }

    static var now: Double { CMClockGetTime(CMClockGetHostTimeClock()).seconds }

    @MainActor func start() {
        // Mouse monitors need no permission. Clicks in our own windows are not reported, which is what we want.
        monitor = NSEvent.addGlobalMonitorForEvents(matching: [.leftMouseDown, .leftMouseUp, .rightMouseDown, .rightMouseUp]) { [weak self] e in
            guard let self, let p = e.cgEvent?.location else { return }
            let point = V2(p.x, p.y), t = e.timestamp
            let down = e.type == .leftMouseDown || e.type == .rightMouseDown
            queue.async { self.write(down ? .down(t, point) : .up(t, point)) }
        }
        queue.async { [self] in
            keyCount = keys
            let timer = DispatchSource.makeTimerSource(queue: queue)
            timer.schedule(deadline: .now(), repeating: 1.0 / 120, leeway: .milliseconds(1))
            timer.setEventHandler { [weak self] in self?.poll() }
            timer.resume()
            self.timer = timer
        }
    }

    func setOrigin(_ t: Double) { queue.async { self.write(.origin(t)) } }

    /// Where the recorded content sits in the video frame, which changes when a window is resized.
    func setContent(_ rect: Rect) {
        queue.async { [self] in
            guard rect != content else { return }
            content = rect
            if let screen { write(.area(Self.now, screen: screen, content: content)) }
        }
    }

    @MainActor func stop() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        queue.sync {
            timer?.cancel()
            timer = nil
            flush()
            try? file.close()
        }
    }

    /// A system-wide count of key presses. It says nothing about which keys, and needs no permission.
    private var keys: UInt32 { CGEventSource.counterForEventType(.combinedSessionState, eventType: .keyDown) }

    private func poll() {
        let t = Self.now
        if tick % 8 == 0 { pollSlow(t) }
        tick += 1
        guard let p = CGEvent(source: nil)?.location else { return }
        if p != last {
            // Mark the end of a rest, so the log doesn't read as a slow drift.
            if let skipped, let last { write(.move(skipped, V2(last.x, last.y))) }
            write(.move(t, V2(p.x, p.y)))
            last = p
            skipped = nil
        } else {
            skipped = t
        }
        if tick % 120 == 0 { flush() }
    }

    private func pollSlow(_ t: Double) {
        let count = keys
        if count != keyCount { keyCount = count; write(.key(t)) }
        let rect: CGRect?
        switch area {
        case .fixed(let r): rect = r
        case .window(let id):
            let info = CGWindowListCopyWindowInfo([.optionIncludingWindow], id) as? [[String: Any]]
            rect = (info?.first?[kCGWindowBounds as String]).flatMap { CGRect(dictionaryRepresentation: $0 as! CFDictionary) }
        }
        if let rect, rect.width > 0 {
            let r = Rect(x: rect.minX, y: rect.minY, w: rect.width, h: rect.height)
            if r != screen { screen = r; write(.area(t, screen: r, content: content)) }
        }
    }

    private func write(_ event: EventLog.Event) { pending += event.line + "\n" }

    private func flush() {
        try? file.write(contentsOf: Data(pending.utf8))
        pending = ""
    }
}
