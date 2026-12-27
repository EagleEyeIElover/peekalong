#if DEBUG
import AppKit
import PeekalongMedia
import SwiftUI

/// `Peekalong --snapshot <recording> <folder>` draws each screen to a PNG and exits. For checking layout.
@MainActor
enum Snapshot {
    /// Checks run in windows nobody can see or click, so they don't disturb whoever is using the Mac, or the reverse.
    static var isHidden = false
    static func hide(_ window: NSWindow) -> Bool {
        guard isHidden else { return false }
        window.alphaValue = 0
        window.ignoresMouseEvents = true
        window.orderFrontRegardless()
        return true
    }

    static func take(recorder: Recorder, fixture: URL, into folder: URL) {
        setvbuf(stdout, nil, _IOLBF, 0)
        Task {
            recorder.refresh()
            recorder.pretendAllowed()
            for dark in [false, true] {
                NSApp.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
                let suffix = dark ? "-dark" : ""
                let popup = FloatingPanel(PopupView(recorder: recorder) {}, key: true)
                popup.place(under: nil)
                let editor = EditorWindow(recording: try await Recording.load(fixture), onTrash: {}, onLibrary: {}) {}
                editor.present()
                let library = LibraryWindow(model: LibraryModel(folder: fixture.deletingLastPathComponent())) {}
                library.present()
                try await Task.sleep(for: .seconds(2))
                print(editor.previewState)
                write(library.content, folder.appendingPathComponent("library\(suffix).png"))
                write(popup.contentView!, folder.appendingPathComponent("popup\(suffix).png"))
                let model = editor.model
                for tab in EditorModel.Tab.allCases {
                    switch tab {
                    case .clip: model.select(.clip(model.clips[0].id))
                    case .zoom: model.zooms.first.map { model.select(.zoom($0.id)) }
                    case .captions: model.captions.first.map { model.select(.caption($0.id)) }
                    }
                    model.tab = tab
                    try await Task.sleep(for: .milliseconds(500))
                    write(editor.content, folder.appendingPathComponent("editor-\(tab.rawValue)\(suffix).png"))
                }
                if !dark { try await exercise(editor); try await handle(editor, folder) }
            }
            exit(0)
        }
    }

    /// Edits like a person would, and checks what the player ends up showing.
    private static func exercise(_ editor: EditorWindow) async throws {
        let model = editor.model, start = model.recording.project
        func settle(_ step: String, _ clips: Int) async throws {
            try await Task.sleep(for: .milliseconds(900))
            let playing = model.player.currentItem?.duration.seconds ?? -1
            let ok = model.clips.count == clips && abs(playing - model.map.duration) < 0.05 && model.cover == nil
            print("\(ok ? "ok  " : "FAIL") \(step): \(model.clips.count) clips, \(model.map.duration) s, player \(playing) s, \(editor.previewState)")
        }
        let n = model.clips.count
        model.seek(1); model.split(); try await settle("split", n + 1)
        model.copyClip(); model.seek(0.5); model.paste(); try await settle("paste inside a clip", n + 3)
        model.deleteSelected(); try await settle("delete", n + 2)
        model.setSpeed(2); try await settle("speed", n + 2)
        model.beginDrag()
        let c = model.clips[0]
        for i in 1...10 { model.trimClip(c, end: c.end - Double(i) * 0.02); try await Task.sleep(for: .milliseconds(16)) }
        print("     cover while trimming: \(model.cover != nil)")
        model.endDrag(); try await settle("trim", n + 2)
        model.moveClip(model.clips[0].id, to: 2); try await settle("move", n + 2)
        model.togglePlay(); try await Task.sleep(for: .seconds(1)); print("     played to \(model.time)"); model.pause()
        var undos = 0
        while model.canUndo { model.undo(); undos += 1 }
        try await settle("undo all, \(undos) steps", n)
        print(model.recording.project == start ? "ok   project restored" : "FAIL project differs after undo")
        while model.canRedo { model.redo() }
        try await settle("redo all", n + 2)
        while model.canUndo { model.undo() }
        try await settle("undo again", n)
    }

    /// Sends real mouse and key events to the window, without touching the actual pointer.
    private static func handle(_ editor: EditorWindow, _ folder: URL) async throws {
        let model = editor.model, window = editor.content.window!, wide = editor.content.bounds.width - 40
        func x(_ t: Double) -> Double { 20 + t * wide / model.span }
        func mouse(_ kind: NSEvent.EventType, _ p: CGPoint) {
            NSApp.postEvent(NSEvent.mouseEvent(with: kind, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                                context: nil, eventNumber: 0, clickCount: 1, pressure: 1)!, atStart: false)
        }
        func drag(_ a: CGPoint, _ b: CGPoint) async throws {
            mouse(.leftMouseDown, a)
            for i in 0...10 { mouse(.leftMouseDragged, CGPoint(x: a.x + (b.x - a.x) * Double(i) / 10, y: a.y)); try await Task.sleep(for: .milliseconds(16)) }
            mouse(.leftMouseUp, b)
            try await Task.sleep(for: .milliseconds(900))
        }
        func click(_ p: CGPoint) async throws { mouse(.leftMouseDown, p); mouse(.leftMouseUp, p); try await Task.sleep(for: .milliseconds(400)) }
        func key(_ c: String, _ code: UInt16, _ flags: NSEvent.ModifierFlags = []) async throws {
            let e = NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: flags, timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber,
                                     context: nil, characters: c, charactersIgnoringModifiers: c, isARepeat: false, keyCode: code)!
            // A locked screen has no key window, and then menu keys have nowhere to go.
            if NSApp.keyWindow == window { NSApp.sendEvent(e) } else if !flags.contains(.command) { window.sendEvent(e) } else if !window.performKeyEquivalent(with: e) {
                func find(_ m: NSMenu) -> NSMenuItem? { m.items.lazy.compactMap { $0.submenu.flatMap(find) ?? ($0.keyEquivalent == c && $0.keyEquivalentModifierMask == flags ? $0 : nil) }.first }
                if let item = NSApp.mainMenu.flatMap(find), window.validateMenuItem(item) { window.perform(item.action!, with: nil) }
            }
            try await Task.sleep(for: .milliseconds(400))
        }
        func check(_ name: String, _ ok: Bool) { print("\(ok ? "ok  " : "FAIL") \(name): \(model.clips.map { String(format: "%.2f-%.2f", $0.start, $0.end) }) at \(model.time)\(window.isVisible ? "" : " WINDOW CLOSED")") }
        /// Pulls edges in, right back out and past the end, watching what is on screen at every step.
        func edges() async throws {
            func grab(_ from: Double, to: Double, _ name: String) async throws {
                mouse(.leftMouseDown, CGPoint(x: from, y: film))
                for i in 1...20 {
                    let at = from + (to - from) * Double(i) / 20
                    mouse(.leftMouseDragged, CGPoint(x: at, y: film)); try await Task.sleep(for: .milliseconds(20))
                    if i == 10 { write(content, folder.appendingPathComponent("drag-\(name).png")) }
                }
                let seen = model.map.duration
                mouse(.leftMouseUp, CGPoint(x: to, y: film))
                try await Task.sleep(for: .milliseconds(900))
                let playing = model.player.currentItem?.duration.seconds ?? -1, shown = model.player.currentTime().seconds
                let ok = abs(model.map.duration - seen) < 0.001 && abs(playing - seen) < 0.05 && abs(shown - model.time) < 0.03 && model.cover == nil
                check("\(name): player \(shown) of \(playing)", ok)
            }
            let full = model.recording.duration
            try await click(CGPoint(x: x(5), y: film))
            try await grab(x(full) - 5, to: x(full * 0.6), "pull the end in")
            check("  room is left to pull it back", model.span > model.map.duration * 1.2)
            try await grab(x(model.map.duration) - 5, to: x(model.map.duration) + wide, "pull it out past the end")
            check("  whole again", model.clips.count == 1 && model.clips[0].end == full)
            mouse(.leftMouseDown, CGPoint(x: x(full) - 5, y: film))
            for t in [0.8, 0.5, 0.7, 1.0, 1.1] { mouse(.leftMouseDragged, CGPoint(x: x(full * t) - 5, y: film)); try await Task.sleep(for: .milliseconds(120)) }
            mouse(.leftMouseUp, CGPoint(x: x(full * 1.1) - 5, y: film)); try await Task.sleep(for: .milliseconds(900))
            check("in and back out in one drag, player \(model.player.currentTime().seconds)", model.clips[0].end == full && model.cover == nil && abs(model.player.currentTime().seconds - model.time) < 0.03)
            try await grab(x(0) + 5, to: x(full * 0.3), "pull the start in")
            try await grab(x(0) + 5, to: x(0) - wide, "pull the start back out")
            check("  whole again", model.clips.count == 1 && model.clips[0].start == 0)
            model.seek(5); model.split(); try await Task.sleep(for: .milliseconds(900))
            try await click(CGPoint(x: x(3), y: film))
            try await grab(x(5) - 7, to: x(8), "over the next clip")
            check("  takes from it, repeats nothing", model.clips.count == 2 && model.clips[0].end == model.clips[1].start && abs(model.map.duration - full) < 0.001)
            try await grab(x(model.clips[0].end) - 7, to: x(full) + 100, "over all of it")
            check("  one clip", model.clips.count == 1 && model.clips[0].end == full)
            try await grab(x(full) - 5, to: x(0) - 50, "down to nothing")
            check("  still there", model.clips.count == 1 && model.clips[0].end > model.clips[0].start)
            try await click(CGPoint(x: x(0) + 8, y: film)); model.select(.clip(model.clips[0].id)); try await Task.sleep(for: .milliseconds(200))
            let width = model.map.duration * wide / model.span
            try await grab(x(0) + width - 3, to: x(0) + width + 2000, "out from nothing")
            check("  grew", model.clips[0].end > full / 2)
            while model.canUndo { model.undo() }
            try await Task.sleep(for: .milliseconds(900))
        }
        let film = 159.0, zooms = 113.0, end = model.clips[0].end
        print("key window: \(window.isKeyWindow)")
        EditorPanel.pretendKey = true
        // Clicks in an app that isn't in front are swallowed, so say it is.
        let isActive = class_getInstanceMethod(NSApplication.self, #selector(getter: NSApplication.isActive))!
        method_setImplementation(isActive, imp_implementationWithBlock({ _ in true } as @convention(block) (AnyObject) -> Bool))
        let isMain = class_getInstanceMethod(NSWindow.self, #selector(getter: NSWindow.isMainWindow))!
        method_setImplementation(isMain, imp_implementationWithBlock({ $0 === window } as @convention(block) (AnyObject) -> Bool))
        defer { EditorPanel.pretendKey = false }
        NotificationCenter.default.post(name: NSWindow.didBecomeKeyNotification, object: window)
        let content = editor.content, spot = CGPoint(x: x(5), y: film)
        print("window \(window.frame) visible \(window.isVisible) hit \(String(describing: content.hitTest(content.superview!.convert(spot, from: nil)).map { type(of: $0) }))")
        try await click(CGPoint(x: 138, y: content.bounds.height - 590)); check("control: Play button", model.isPlaying); model.pause()
        try await click(CGPoint(x: x(9), y: 197)); check("control: ruler", abs(model.time - 9) < 0.1)
        try await click(CGPoint(x: x(5), y: film)); check("click a clip", abs(model.time - 5) < 0.1 && model.selectedClip != nil)
        try await key("b", 11, .command); check("Command-B splits", model.clips.count == 2)
        let first = model.clips[0].id
        try await drag(CGPoint(x: x(2), y: film), CGPoint(x: x(12), y: film)); check("drag a clip later", model.clips.last?.id == first)
        try await key("z", 6, .command); check("Command-Z", model.clips.first?.id == first)
        try await click(CGPoint(x: x(8), y: film))
        try await drag(CGPoint(x: x(model.map.duration) - 5, y: film), CGPoint(x: x(model.map.duration) - 5 - 2 * wide / model.span, y: film))
        check("drag the end edge", abs(model.clips.last!.end - (end - 2)) < 0.1)
        try await key("c", 8, .command); try await key("v", 9, .command); check("Command-C, Command-V", model.clips.count >= 3)
        try await key("\u{7f}", 51); check("Delete", model.clips.count >= 2)
        try await key(" ", 49); check("Space plays", model.isPlaying); try await key(" ", 49); check("Space pauses", !model.isPlaying)
        while model.canUndo { model.undo() }
        try await Task.sleep(for: .milliseconds(600))
        try await edges()
        let zoom = model.zooms[0]
        try await drag(CGPoint(x: x((zoom.start + zoom.end) / 2), y: zooms), CGPoint(x: x((zoom.start + zoom.end) / 2 - 0.5), y: zooms))
        check("drag a zoom, \(model.zooms[0].start - zoom.start)", abs(model.zooms[0].start - zoom.start + 0.5) < 0.1)
        while model.canUndo { model.undo() }
        guard !model.captions.isEmpty else { return }
        model.select(.caption(model.captions[0].id))
        try await Task.sleep(for: .milliseconds(400))
        func fields(_ v: NSView) -> [NSTextField] { (v as? NSTextField).map { [$0] } ?? v.subviews.flatMap(fields) }
        guard let field = fields(editor.content).first(where: { $0.isEditable }) else { return print("FAIL no caption field") }
        window.makeFirstResponder(field)
        try await Task.sleep(for: .milliseconds(200))
        for (c, code) in [("[", 33), (" ", 49), ("a", 0)] as [(String, UInt16)] { try await key(c, code) }
        check("typing in a caption: \(model.captions[0].text)", model.captions[0].text.contains("a") && !model.isPlaying && model.clips.count == 1)
        model.select(nil)
        while model.canUndo { model.undo() }
        try await Task.sleep(for: .milliseconds(400))
    }

    /// Clicking the Dock icon should bring back an open window, and offer the popup only when there is none.
    static func dock(_ app: AppDelegate, recording: URL, open: @escaping (URL) -> Void) {
        func popups() -> Int { NSApp.windows.filter { $0 is FloatingPanel && $0.isVisible }.count }
        Task {
            func reopen() async { _ = app.applicationShouldHandleReopen(NSApp, hasVisibleWindows: true); try? await Task.sleep(for: .milliseconds(300)) }
            open(recording)
            try? await Task.sleep(for: .seconds(2))
            await reopen()
            print(popups() == 0 ? "ok   editor open: no popup" : "FAIL popup over editor")
            for window in NSApp.windows where window is EditorPanel { window.close() }
            await reopen()
            print(popups() == 1 ? "ok   nothing open: popup" : "FAIL no popup")
            exit(0)
        }
    }

    /// `Peekalong --capture <seconds> <folder>` records the screen with and without the menu bar and Dock.
    static func capture(seconds: Double, into folder: URL) {
        Task {
            do {
                for bars in [true, false] {
                    let engine = CaptureEngine(options: CaptureOptions(source: .display(CGMainDisplayID()), showsBars: bars), library: folder.appendingPathComponent(bars ? "bars" : "plain"))
                    try await engine.start()
                    try await Task.sleep(for: .seconds(seconds))
                    try await engine.stop()
                }
            } catch { try? "\(error)".write(to: folder.appendingPathComponent("error.txt"), atomically: true, encoding: .utf8) }
            exit(0)
        }
    }

    private static func write(_ view: NSView, _ url: URL) {
        guard let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
