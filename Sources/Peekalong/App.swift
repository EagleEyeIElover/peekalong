import AppKit
import Carbon.HIToolbox
import Combine
import PeekalongMedia
import SwiftUI

@main
enum Main {
    @MainActor static func main() {
        let app = NSApplication.shared, delegate = AppDelegate()
        app.delegate = delegate
        app.setActivationPolicy(.accessory)
        withExtendedLifetime(delegate) { app.run() }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    private let recorder = Recorder()
    private var item: NSStatusItem!
    private var popup: FloatingPanel?
    private var stopPill: FloatingPanel?
    private var library: LibraryWindow?
    private var editors: [URL: EditorWindow] = [:]
    private var watching: Set<AnyCancellable> = []
    private var hotKey: HotKey?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.mainMenu = MainMenu.make()
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(clicked)
        item.button?.imagePosition = .imageOnly
        recorder.onFinished = { [weak self] in self?.edit($0) }
        recorder.openLibrary = { [weak self] in self?.showLibrary() }
        recorder.$state.sink { [weak self] in self?.show($0) }.store(in: &watching)
        hotKey = HotKey { [weak self] in self?.toggle() }
        #if DEBUG
        if let i = CommandLine.arguments.firstIndex(of: "--dock") {
            return Snapshot.dock(self, recording: URL(fileURLWithPath: CommandLine.arguments[i + 1])) { [weak self] in self?.edit($0) }
        }
        if let i = CommandLine.arguments.firstIndex(of: "--capture") {
            return Snapshot.capture(seconds: Double(CommandLine.arguments[i + 1])!, into: URL(fileURLWithPath: CommandLine.arguments[i + 2]))
        }
        if let i = CommandLine.arguments.firstIndex(of: "--snapshot") {
            Snapshot.isHidden = true
            for state in [Recorder.State.recording, .idle] {
                show(state)
                let b = item.button!, image = b.cell!.imageRect(forBounds: b.bounds)
                print("menu bar item: \(b.frame.width) pt wide, icon centred at \(image.midX)")
            }
            stopPill?.orderOut(nil)
            Snapshot.take(recorder: recorder, fixture: URL(fileURLWithPath: CommandLine.arguments[i + 1]), into: URL(fileURLWithPath: CommandLine.arguments[i + 2]))
            return
        }
        #endif
        showPopup()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows: Bool) -> Bool {
        // With a window open, the Dock icon just brings it back.
        if library != nil || !editors.isEmpty { hidePopup(); return true }
        if !recorder.state.isBusy { showPopup() }
        return false
    }

    /// Never lose a recording to a quit.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard recorder.state.isBusy else { return .terminateNow }
        Task {
            while recorder.state.isBusy {
                await recorder.stop()
                try? await Task.sleep(for: .milliseconds(50))
            }
            NSApp.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    @objc private func clicked() {
        if recorder.state.isBusy { toggle() } else if popup?.isVisible == true { hidePopup() } else { showPopup() }
    }

    private func toggle() {
        Task {
            switch recorder.state {
            case .idle: await recorder.start()
            case .recording: await recorder.stop()
            case .starting, .saving: break
            }
        }
    }

    private func show(_ state: Recorder.State) {
        guard let button = item.button else { return }
        switch state {
        case .idle:
            button.image = MenuBarIcon.image("cursorarrow.rays", "Peekalong")
            stopPill?.orderOut(nil)
            if recorder.message != nil { windowClosed(); showPopup() }
        case .starting:
            hidePopup()
        case .recording:
            button.image = MenuBarIcon.image("stop.fill", "Stop recording")
            if stopPill == nil { stopPill = FloatingPanel(StopPill { [weak self] in self?.toggle() }, key: false) }
            if stopPill?.isVisible == false { stopPill?.placeAtBottom() }
        case .saving:
            button.image = MenuBarIcon.image("ellipsis", "Saving")
            // Claim the front now, while the person's click or shortcut still counts as a request to open something.
            NSApp.setActivationPolicy(.regular)
            NSApp.activate(ignoringOtherApps: true)
            stopPill?.orderOut(nil)
        }
    }

    private func showPopup() {
        if popup == nil {
            popup = FloatingPanel(PopupView(recorder: recorder) { [weak self] in self?.toggle() }, key: true)
        }
        recorder.refresh()
        // With a crowded menu bar macOS hides the icon, so fall back to the screen corner.
        let anchor = item.button?.window.flatMap { $0.occlusionState.contains(.visible) ? $0.frame : nil }
        popup?.place(under: anchor)
    }

    private func hidePopup() { popup?.orderOut(nil) }

    @objc func showLibrary() {
        hidePopup()
        if library == nil {
            library = LibraryWindow(model: LibraryModel(
                active: { [weak self] in self?.recorder.activeFolder },
                open: { [weak self] in self?.edit($0) },
                rename: { [weak self] url, title in
                    if let editor = self?.editors[url] { editor.rename(title) }
                    try? Recording.rename(url, to: title)
                },
                trash: { [weak self] in self?.trash($0) },
                record: { [weak self] in self?.library?.close(); self?.showPopup() }
            )) { [weak self] in self?.library = nil; self?.windowClosed() }
        }
        library?.present()
    }

    private func windowClosed() {
        if editors.isEmpty, library == nil { NSApp.setActivationPolicy(.accessory) } else { library?.refresh() }
    }

    private func trash(_ url: URL) {
        editors[url]?.close()
        NSWorkspace.shared.recycle([url]) { [weak self] _, error in
            DispatchQueue.main.async {
                self?.library?.refresh()
                if let error { NSAlert(error: error).runModal() }
            }
        }
    }

    private func edit(_ url: URL) {
        if let open = editors[url] { return open.present() }
        Task {
            do {
                let recording = try await Recording.load(url)
                if let open = editors[url] { return open.present() } // opened twice while loading
                let editor = EditorWindow(recording: recording, onTrash: { [weak self] in self?.trash(url) }, onLibrary: { [weak self] in self?.showLibrary() }) { [weak self] in
                    self?.editors[url] = nil
                    self?.windowClosed()
                }
                editors[url] = editor
                editor.present()
            } catch {
                windowClosed()
                recorder.message = error.localizedDescription
                showPopup()
            }
        }
    }
}

func clock(_ seconds: Double) -> String {
    let s = max(0, Int(seconds))
    return s >= 3600 ? String(format: "%d:%02d:%02d", s / 3600, s / 60 % 60, s % 60) : String(format: "%d:%02d", s / 60, s % 60)
}

/// Control-Option-R, anywhere. Carbon hot keys need no permission.
@MainActor
final class HotKey {
    static let label = "⌃⌥R"
    private var reference: EventHotKeyRef?
    private let action: () -> Void

    init(_ action: @escaping () -> Void) {
        self.action = action
        var type = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, context in
            let me = Unmanaged<HotKey>.fromOpaque(context!).takeUnretainedValue()
            MainActor.assumeIsolated { me.action() }
            return noErr
        }, 1, &type, Unmanaged.passUnretained(self).toOpaque(), nil)
        RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x5045454B, id: 1),
                            GetApplicationEventTarget(), 0, &reference)
    }
}

enum MainMenu {
    @MainActor static func make() -> NSMenu {
        let main = NSMenu()
        func add(_ title: String, _ items: [NSMenuItem]) {
            let menu = NSMenu(title: title), holder = NSMenuItem()
            items.forEach(menu.addItem)
            holder.submenu = menu
            main.addItem(holder)
        }
        add("Peekalong", [
            NSMenuItem(title: "About Peekalong", action: #selector(NSApplication.orderFrontStandardAboutPanel(_:)), keyEquivalent: ""),
            .separator(),
            NSMenuItem(title: "Quit Peekalong", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q"),
        ])
        func item(_ title: String, _ action: Selector, _ key: String, _ modifiers: NSEvent.ModifierFlags = .command) -> NSMenuItem {
            let i = NSMenuItem(title: title, action: action, keyEquivalent: key)
            i.keyEquivalentModifierMask = modifiers
            return i
        }
        // These reach a text field while typing in one, and the editor window otherwise.
        add("Edit", [
            item("Undo", #selector(EditorPanel.undo(_:)), "z"),
            item("Redo", #selector(EditorPanel.redo(_:)), "z", [.command, .shift]),
            .separator(),
            item("Cut", #selector(NSText.cut(_:)), "x"),
            item("Copy", #selector(NSText.copy(_:)), "c"),
            item("Paste", #selector(NSText.paste(_:)), "v"),
            item("Duplicate", #selector(EditorPanel.duplicateClip(_:)), "d"),
            item("Select All", #selector(NSText.selectAll(_:)), "a"),
            .separator(),
            item("Split at Playhead", #selector(EditorPanel.splitClip(_:)), "b"),
            item("Trim Start to Playhead", #selector(EditorPanel.trimStart(_:)), "[", []),
            item("Trim End to Playhead", #selector(EditorPanel.trimEnd(_:)), "]", []),
        ])
        add("Window", [
            NSMenuItem(title: "Library", action: #selector(AppDelegate.showLibrary), keyEquivalent: "l"),
            NSMenuItem(title: "Close", action: #selector(NSWindow.performClose(_:)), keyEquivalent: "w"),
            NSMenuItem(title: "Minimize", action: #selector(NSWindow.performMiniaturize(_:)), keyEquivalent: "m"),
        ])
        return main
    }
}

extension NSWindow {
    /// Plain activation is only a request, which macOS can ignore for a menu bar app. The window must appear regardless.
    func bringToFront() {
        #if DEBUG
        if Snapshot.hide(self) { return }
        #endif
        NSApp.setActivationPolicy(.regular) // a Dock icon and menus while a window is open
        NSApp.activate(ignoringOtherApps: true)
        if isMiniaturized { deminiaturize(nil) }
        makeKeyAndOrderFront(nil)
        orderFrontRegardless()
    }
}

/// A small borderless panel sized to its SwiftUI content.
final class FloatingPanel: NSPanel, NSWindowDelegate {
    private let takesKey: Bool
    private let host: NSHostingView<AnyView>

    init(_ content: some View, key: Bool) {
        takesKey = key
        host = NSHostingView(rootView: AnyView(content.tint(.brand)))
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: true)
        contentView = host
        isOpaque = false
        backgroundColor = .clear
        hasShadow = true
        level = .statusBar
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        isReleasedWhenClosed = false
        delegate = self
    }

    override var canBecomeKey: Bool { takesKey }
    override func cancelOperation(_ sender: Any?) { orderOut(nil) }
    func windowDidResignKey(_ notification: Notification) { if takesKey { orderOut(nil) } }

    func place(under anchor: NSRect?) {
        let size = host.fittingSize
        guard let screen = NSScreen.screens.first(where: { anchor.map($0.frame.intersects) ?? false }) ?? NSScreen.main else { return }
        let area = screen.visibleFrame
        let x = min((anchor?.midX ?? area.maxX) - size.width / 2, area.maxX - size.width - 8)
        setFrame(NSRect(x: max(area.minX + 8, x), y: area.maxY - size.height - 6, width: size.width, height: size.height), display: true)
        #if DEBUG
        if Snapshot.hide(self) { return }
        #endif
        makeKeyAndOrderFront(nil)
        invalidateShadow()
    }

    func placeAtBottom() {
        let size = host.fittingSize
        guard let area = NSScreen.main?.visibleFrame else { return }
        setFrame(NSRect(x: area.midX - size.width / 2, y: area.minY + 16, width: size.width, height: size.height), display: true)
        isMovableByWindowBackground = true
        #if DEBUG
        if Snapshot.hide(self) { return }
        #endif
        orderFrontRegardless()
        invalidateShadow()
    }
}

extension Color {
    static let brand = Color(red: 0.80, green: 0.33, blue: 0.20)
}
