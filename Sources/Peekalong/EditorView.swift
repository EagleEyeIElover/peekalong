import AVFoundation
import PeekalongCore
import PeekalongMedia
import SwiftUI

/// The editor's window. Handles editing keys, unless someone is typing in a text field.
@MainActor
final class EditorPanel: NSWindow {
    var model: EditorModel!
    private var isTyping: Bool { firstResponder is NSText }
    #if DEBUG
    /// Lets checks click in the window while the Mac is locked, when nothing can be active.
    static var pretendKey = false
    override var isKeyWindow: Bool { Self.pretendKey || super.isKeyWindow }
    #endif

    override func performKeyEquivalent(with event: NSEvent) -> Bool {
        let modifiers = event.modifierFlags.intersection([.command, .shift, .option, .control])
        if !isTyping, modifiers == .command {
            switch event.charactersIgnoringModifiers {
            case "x": model.cutClip(); return true
            case "c": model.copyClip(); return true
            case "v": model.paste(); return true
            default: break
            }
        }
        return super.performKeyEquivalent(with: event)
    }

    override func keyDown(with event: NSEvent) {
        let far = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 49: if !event.isARepeat { model.togglePlay() } // space
        case 51, 117: model.deleteSelected()
        case 123: model.pause(); model.seek(model.time - (far ? 1 : 1 / 30.0))
        case 124: model.pause(); model.seek(model.time + (far ? 1 : 1 / 30.0))
        case 53: model.select(nil)
        default: super.keyDown(with: event)
        }
    }

    @objc func undo(_ sender: Any?) { if let text = typingUndo, text.canUndo { text.undo() } else { model.undo() } }
    @objc func redo(_ sender: Any?) { if let text = typingUndo, text.canRedo { text.redo() } else { model.redo() } }
    private var typingUndo: UndoManager? { isTyping ? firstResponder?.undoManager : nil }
    @objc func cut(_ sender: Any?) { model.cutClip() }
    @objc func copy(_ sender: Any?) { model.copyClip() }
    @objc func paste(_ sender: Any?) { model.paste() }
    @objc func duplicateClip(_ sender: Any?) { model.duplicate() }
    @objc func splitClip(_ sender: Any?) { model.split() }
    @objc func trimStart(_ sender: Any?) { model.trimToPlayhead(start: true) }
    @objc func trimEnd(_ sender: Any?) { model.trimToPlayhead(start: false) }

    override func validateMenuItem(_ item: NSMenuItem) -> Bool {
        switch item.action {
        case #selector(undo(_:)): model.canUndo || typingUndo?.canUndo == true
        case #selector(redo(_:)): model.canRedo || typingUndo?.canRedo == true
        case #selector(cut(_:)): model.selectedClip != nil && model.canDelete
        case #selector(copy(_:)), #selector(duplicateClip(_:)): model.selectedClip != nil
        case #selector(paste(_:)): model.canPaste
        case #selector(splitClip(_:)): model.canSplit
        // These are plain keys, which must still type a bracket in a caption.
        case #selector(trimStart(_:)), #selector(trimEnd(_:)): model.canSplit && !isTyping
        default: super.validateMenuItem(item)
        }
    }
}

@MainActor
final class EditorWindow: NSObject, NSWindowDelegate {
    private let window: EditorPanel
    let model: EditorModel
    private let onClose: () -> Void

    init(recording: Recording, onTrash: @escaping () -> Void, onLibrary: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let model = EditorModel(recording)
        self.model = model
        window = EditorPanel(contentRect: NSRect(x: 0, y: 0, width: 1180, height: 820),
                             styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.model = model
        window.title = recording.title
        window.isReleasedWhenClosed = false
        window.delegate = self
        let view = EditorView(model: model, trash: onTrash, library: onLibrary)
        window.contentView = NSHostingView(rootView: view.tint(.brand))
        window.contentMinSize = NSSize(width: 960, height: 660)
        window.center()
    }

    var content: NSView { window.contentView! }
    #if DEBUG
    /// Whether the preview is really showing video, which a view snapshot can't tell.
    var previewState: String {
        func find(_ v: NSView) -> AVPlayerLayer? { v.layer as? AVPlayerLayer ?? v.subviews.lazy.compactMap(find).first }
        guard let l = find(content) else { return "no player layer" }
        return "ready=\(l.isReadyForDisplay) video=\(l.videoRect) at=\(l.player?.currentTime().seconds ?? -1) cover=\(model.cover != nil) item error=\(String(describing: l.player?.currentItem?.error))"
    }
    #endif

    func present() { window.bringToFront() }

    func close() { window.close() }
    func rename(_ title: String) {
        model.rename(title)
        window.title = model.recording.title
    }

    func windowWillClose(_ notification: Notification) { model.close(); onClose() }
}

struct EditorView: View {
    @ObservedObject var model: EditorModel
    var trash: () -> Void
    var library: () -> Void
    @State private var confirmingTrash = false
    /// 1 fits the whole video in the window.
    @State private var magnification = 1.0

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 0) {
                preview.padding(20)
                Divider()
                VStack(spacing: 0) {
                    Inspector(model: model)
                    Divider()
                    saving.padding(14)
                }
                .frame(width: 290)
            }
            Divider()
            VStack(spacing: 10) {
                toolbar
                EditTimeline(model: model, playhead: model.playhead, magnification: magnification)
                Divider()
                LookBar(model: model)
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .frame(minWidth: 960, minHeight: 660)
        .background(Color(nsColor: .windowBackgroundColor))
        .confirmationDialog("Move this recording to the Trash?", isPresented: $confirmingTrash) {
            Button("Move to Trash", role: .destructive, action: trash)
        } message: { Text("Videos you already saved are not affected.") }
    }

    private var preview: some View {
        GeometryReader { g in
            PlayerView(player: model.player)
                .overlay { if let cover = model.cover { Image(decorative: cover, scale: 1).resizable().scaledToFit() } }
                .contentShape(Rectangle())
                .onTapGesture { p in
                    let canvas = model.recording.canvas(shortSide: 1000), k = min(g.size.width / canvas.width, g.size.height / canvas.height)
                    let size = CGSize(width: canvas.width * k, height: canvas.height * k)
                    model.clickedPreview(V2((p.x - (g.size.width - size.width) / 2) / size.width, (p.y - (g.size.height - size.height) / 2) / size.height))
                }
        }
        .accessibilityElement()
        .accessibilityLabel("Preview")
    }

    private var toolbar: some View {
        HStack(spacing: 8) {
            Button(action: library) { Label("Library", systemImage: "square.grid.2x2") }.help("See all your recordings")
            Button { model.togglePlay() } label: { Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").frame(width: 18) }
                .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
                .help("Play or pause (Space)")
            Clock(playhead: model.playhead, total: model.map.duration)
            Spacer(minLength: 8)
            PlayheadButtons(model: model, playhead: model.playhead)
            icon("Undo", "arrow.uturn.backward", "⌘Z", model.canUndo) { model.undo() }
            icon("Redo", "arrow.uturn.forward", "⇧⌘Z", model.canRedo) { model.redo() }
            Spacer(minLength: 8)
            Slider(value: $magnification, in: 1...12) { Text("Timeline size") } minimumValueLabel: { Image(systemName: "minus.magnifyingglass") } maximumValueLabel: { Image(systemName: "plus.magnifyingglass") }
                .labelsHidden().frame(width: 120).foregroundStyle(.secondary).tint(.secondary)
                .help("Stretch the timeline for finer edits")
            Menu {
                Button("Plan Zooms Again") { model.resetZooms() }.disabled(model.recording.project.strength == .off)
                Divider()
                Button("Move Recording to Trash…") { confirmingTrash = true }
            } label: { Image(systemName: "ellipsis") }
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More")
        }
        .tint(.primary)
    }

    private func icon(_ name: String, _ symbol: String, _ keys: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: symbol) }.disabled(!enabled).help("\(name) (\(keys))").accessibilityLabel(name)
    }

    @ViewBuilder private var saving: some View {
        VStack(alignment: .leading, spacing: 8) {
            switch model.export {
            case .running(let p):
                HStack {
                    ProgressView(value: p).accessibilityLabel("Saving")
                    Button("Cancel") { model.cancelExport() }
                }
            default:
                switch model.export {
                case .saved(let url): Button("Saved. Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.link)
                case .copied: Text("Copied, ready to paste").foregroundStyle(.secondary)
                case .failed(let why): Text(why).foregroundStyle(.red).lineLimit(3).help(why)
                default: EmptyView()
                }
                HStack {
                    Button("Copy Video") { model.copyVideo() }.tint(.primary).help("Copy the finished video, ready to paste into another app")
                    Spacer()
                    Menu("Save Video") {
                        Button("Up to 1080p") { model.save(.hd) }
                        Button("Full size") { model.save(.full) }
                    } primaryAction: { model.save(.hd) }
                        .menuStyle(.button)
                        .buttonStyle(.borderedProminent)
                        .fixedSize()
                        .keyboardShortcut("s")
                }
            }
        }
    }
}

private struct Clock: View {
    @ObservedObject var playhead: Playhead
    var total: Double
    var body: some View {
        Text("\(clock(playhead.time)) of \(clock(total.rounded()))").monospacedDigit().foregroundStyle(.secondary).fixedSize()
    }
}

/// The editing buttons, some of which depend on where the playhead is.
private struct PlayheadButtons: View {
    @ObservedObject var model: EditorModel
    @ObservedObject var playhead: Playhead

    var body: some View {
        button("Split", "scissors", "Cut the clip in two at the playhead (⌘B)", model.canSplit) { model.split() }
        button("Copy", "doc.on.doc", "Copy the selected clip (⌘C)", model.selectedClip != nil) { model.copyClip() }
        button("Paste", "doc.on.clipboard", "Paste at the playhead (⌘V)", model.canPaste) { model.paste() }
        button("Delete", "trash", "Delete what is selected (Delete)", model.canDelete) { model.deleteSelected() }
        button("Add Zoom", "plus.magnifyingglass", "Add a zoom at the playhead", model.canAddZoom) { model.addZoom() }
    }
    private func button(_ name: String, _ symbol: String, _ help: String, _ enabled: Bool, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Label(name, systemImage: symbol) }.disabled(!enabled).help(help).fixedSize()
    }
}

struct Swatch: View {
    var backdrop: Backdrop

    private func color(_ hex: UInt32) -> Color {
        Color(red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255)
    }
    var body: some View {
        let (a, b) = backdrop.colors
        RoundedRectangle(cornerRadius: 5)
            .fill(LinearGradient(colors: [color(a), color(b)], startPoint: .topLeading, endPoint: .bottomTrailing))
            .frame(width: 22, height: 22)
            .overlay(RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.15)))
    }
}

struct CursorIcon: View {
    var style: CursorStyle
    var body: some View {
        if let image = CursorArt.picture(style, height: 96, centered: true) {
            Image(decorative: image, scale: 1).resizable().interpolation(.high).frame(width: 24, height: 24)
        } else {
            Image(systemName: "eye.slash").foregroundStyle(.secondary)
        }
    }
}

struct PlayerView: NSViewRepresentable {
    let player: AVPlayer
    final class LayerView: NSView {
        override func makeBackingLayer() -> CALayer { AVPlayerLayer() }
    }
    func makeNSView(context: Context) -> LayerView {
        let view = LayerView()
        view.wantsLayer = true
        (view.layer as? AVPlayerLayer)?.player = player
        return view
    }
    func updateNSView(_ view: LayerView, context: Context) {}
}
