import AVFoundation
import PeekalongCore
import PeekalongMedia
import SwiftUI

@MainActor
final class EditorWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let model: EditorModel
    private let onClose: () -> Void

    init(recording: Recording, onTrash: @escaping () -> Void, onLibrary: @escaping () -> Void, onClose: @escaping () -> Void) {
        self.onClose = onClose
        let model = EditorModel(recording)
        self.model = model
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 760),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = recording.title
        window.isReleasedWhenClosed = false
        window.delegate = self
        let view = EditorView(model: model, trash: onTrash, library: onLibrary)
        window.contentView = NSHostingView(rootView: view.tint(.brand))
        window.contentMinSize = NSSize(width: 760, height: 560)
        window.center()
    }

    var content: NSView { window.contentView! }
    #if DEBUG
    /// Whether the preview is really showing video, which a view snapshot can't tell.
    var previewState: String {
        func find(_ v: NSView) -> AVPlayerLayer? { v.layer as? AVPlayerLayer ?? v.subviews.lazy.compactMap(find).first }
        guard let l = find(content) else { return "no player layer" }
        return "ready=\(l.isReadyForDisplay) video=\(l.videoRect) item error=\(String(describing: l.player?.currentItem?.error))"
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

    private var project: Project { model.recording.project }

    var body: some View {
        VStack(spacing: 0) {
            PlayerView(player: model.player)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .padding(20)
                .contentShape(Rectangle())
                .onTapGesture { model.togglePlay() }
                .accessibilityLabel("Preview")
            VStack(spacing: 14) {
                transport
                Timeline(model: model)
                Divider()
                options
            }
            .padding(.horizontal, 20)
            .padding(.bottom, 16)
        }
        .frame(minWidth: 760, minHeight: 560)
        .background(Color(nsColor: .windowBackgroundColor))
        .onDeleteCommand { model.removeSelected() }
        .confirmationDialog("Move this recording to the Trash?", isPresented: $confirmingTrash) {
            Button("Move to Trash", role: .destructive, action: trash)
        } message: { Text("Videos you already saved are not affected.") }
    }

    private var transport: some View {
        HStack(spacing: 12) {
            Button(action: library) { Label("Library", systemImage: "square.grid.2x2") }
                .help("See all your recordings")
            Button { model.togglePlay() } label: { Image(systemName: model.isPlaying ? "pause.fill" : "play.fill").frame(width: 18) }
                .keyboardShortcut(.space, modifiers: [])
                .accessibilityLabel(model.isPlaying ? "Pause" : "Play")
            Text("\(clock(model.time - model.trim.start)) of \(clock(model.trim.duration.rounded()))").monospacedDigit().foregroundStyle(.secondary)
            Spacer()
            Button("Remove Zoom") { model.removeSelected() }.disabled(model.selection == nil)
            Button("Add Zoom") { model.addZoom() }.disabled(!model.canAddZoom)
                .help("Add a zoom at the playhead")
            Menu {
                Button("Plan Zooms Again") { model.resetZooms() }.disabled(project.strength == .off)
                Divider()
                Button("Move Recording to Trash…") { confirmingTrash = true }
            } label: { Image(systemName: "ellipsis") }
                .menuIndicator(.hidden)
                .fixedSize()
                .accessibilityLabel("More")
        }
        .tint(.primary)
    }

    private var options: some View {
        VStack(spacing: 12) {
            HStack(spacing: 18) {
                Picker("Zoom", selection: Binding(get: { project.strength }, set: model.setStrength)) {
                    ForEach(ZoomStrength.allCases, id: \.self) { Text($0.label) }
                }.fixedSize()
                HStack(spacing: 4) {
                    Text("Cursor").padding(.trailing, 4)
                    ForEach(CursorStyle.allCases, id: \.self) { c in
                        choice("\(c.rawValue.capitalized) cursor", c == project.style.cursor) { model.setCursor(c) } label: { CursorIcon(style: c) }
                    }
                }
                Slider(value: Binding(get: { project.style.cursorSize }, set: model.setCursorSize), in: Style.cursorSizes) { Text("Size") }
                    .frame(width: 170)
                    .disabled(project.style.cursor == .hidden)
                    .accessibilityLabel("Cursor size")
                    .accessibilityValue(String(format: "%.1f times", project.style.cursorSize))
                Spacer(minLength: 0)
            }
            HStack(spacing: 18) {
                Picker("Frame", selection: Binding(get: { project.style.frame }, set: model.setFrame)) {
                    ForEach(FrameStyle.allCases, id: \.self) { Text($0.rawValue.capitalized) }
                }.fixedSize()
                if project.style.frame != .none {
                    HStack(spacing: 4) {
                        ForEach(Backdrop.allCases, id: \.self) { b in
                            choice("\(b.rawValue.capitalized) backdrop", b == project.style.backdrop) { model.setBackdrop(b) } label: { Swatch(backdrop: b) }
                        }
                    }
                }
                Spacer(minLength: 0)
                saving
            }
        }
    }

    private func choice(_ name: String, _ selected: Bool, _ pick: @escaping () -> Void, @ViewBuilder label: () -> some View) -> some View {
        Button(action: pick) {
            label().frame(width: 24, height: 24).padding(3)
                .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.brand, lineWidth: selected ? 2 : 0))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(name)
        .accessibilityLabel(name)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    @ViewBuilder private var saving: some View {
        switch model.export {
        case .running(let p):
            ProgressView(value: p).frame(width: 130).accessibilityLabel("Saving")
            Button("Cancel") { model.cancelExport() }
        default:
            switch model.export {
            case .saved(let url): Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }.buttonStyle(.link)
            case .copied: Text("Copied").foregroundStyle(.secondary)
            case .failed(let why): Text(why).foregroundStyle(.red).lineLimit(2).help(why)
            default: EmptyView()
            }
            Button("Copy") { model.copy() }.tint(.primary).help("Copy the finished video, ready to paste")
            Menu("Save") {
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

private struct Swatch: View {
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

private struct CursorIcon: View {
    var style: CursorStyle
    var body: some View {
        if let image = CursorArt.picture(style, height: 96) {
            Image(decorative: image, scale: 1).resizable().interpolation(.high).frame(width: 24, height: 24)
        } else {
            Image(systemName: "eye.slash").foregroundStyle(.secondary)
        }
    }
}

private struct PlayerView: NSViewRepresentable {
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

/// A filmstrip with trim handles, and the zooms beneath it.
private struct Timeline: View {
    @ObservedObject var model: EditorModel
    @State private var dragged: ZoomSegment?
    private let strip = 52.0, lane = 24.0, space = "timeline"

    var body: some View {
        GeometryReader { g in
            let width = g.size.width, perSecond = width / max(model.recording.duration, 0.001)
            VStack(alignment: .leading, spacing: 6) {
                film(width, perSecond)
                ZStack(alignment: .topLeading) {
                    RoundedRectangle(cornerRadius: 6).fill(.primary.opacity(0.05))
                    if model.zooms.isEmpty {
                        Text("No zooms. Use Add Zoom to place one at the playhead.").font(.callout).foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, maxHeight: .infinity)
                    }
                    ForEach(model.zooms) { block($0, perSecond) }
                }
                .frame(height: lane)
                .opacity(model.recording.project.strength == .off ? 0.35 : 1)
            }
            .overlay(alignment: .topLeading) {
                Capsule().fill(.primary).frame(width: 2, height: strip + lane + 6)
                    .offset(x: min(width - 2, model.time * perSecond)).allowsHitTesting(false).accessibilityHidden(true)
            }
            .coordinateSpace(name: space)
        }
        .frame(height: strip + lane + 6)
    }

    private func film(_ width: Double, _ perSecond: Double) -> some View {
        let from = model.trim.start * perSecond, to = model.trim.end * perSecond
        return ZStack(alignment: .topLeading) {
            HStack(spacing: 0) {
                ForEach(Array(model.thumbnails.enumerated()), id: \.offset) { _, image in
                    Image(decorative: image, scale: 1).resizable().scaledToFill().frame(width: width / 14, height: strip).clipped()
                }
            }
            .frame(width: width, height: strip, alignment: .leading)
            .background(.primary.opacity(0.08))
            Rectangle().fill(.black.opacity(0.55)).frame(width: max(0, from), height: strip)
            Rectangle().fill(.black.opacity(0.55)).frame(width: max(0, width - to), height: strip).offset(x: to)
            RoundedRectangle(cornerRadius: 6).strokeBorder(Color.brand, lineWidth: 2)
                .frame(width: max(0, to - from), height: strip).offset(x: from).allowsHitTesting(false)
        }
        .clipShape(RoundedRectangle(cornerRadius: 6))
        .contentShape(Rectangle())
        .gesture(DragGesture(minimumDistance: 0, coordinateSpace: .named(space)).onChanged { model.selection = nil; model.seek($0.location.x / perSecond) })
        .accessibilityElement()
        .accessibilityLabel("Playhead")
        .accessibilityValue(clock(model.time))
        .accessibilityAdjustableAction { model.seek(model.time + ($0 == .increment ? 1 : -1)) }
        .overlay(alignment: .topLeading) { handle("Start", from) { model.setTrim(start: $0 / perSecond) } step: { model.setTrim(start: model.trim.start + $0) } }
        .overlay(alignment: .topLeading) { handle("End", to - 12) { model.setTrim(end: $0 / perSecond) } step: { model.setTrim(end: model.trim.end + $0) } }
    }

    private func handle(_ name: String, _ x: Double, drag: @escaping (Double) -> Void, step: @escaping (Double) -> Void) -> some View {
        RoundedRectangle(cornerRadius: 4).fill(Color.brand).frame(width: 12, height: strip)
            .overlay(Capsule().fill(.white).frame(width: 2, height: 16))
            .contentShape(Rectangle().inset(by: -4))
            .offset(x: x)
            .gesture(DragGesture(minimumDistance: 1, coordinateSpace: .named(space)).onChanged { drag($0.location.x) })
            .accessibilityElement()
            .accessibilityLabel("Trim \(name.lowercased())")
            .accessibilityValue(clock(name == "Start" ? model.trim.start : model.trim.end))
            .accessibilityAdjustableAction { step($0 == .increment ? 0.5 : -0.5) }
    }

    private func block(_ zoom: ZoomSegment, _ perSecond: Double) -> some View {
        let selected = model.selection == zoom.id, width = max(10, (zoom.end - zoom.start) * perSecond)
        func edge(_ alignment: Alignment, _ apply: @escaping (ZoomSegment, Double) -> Void) -> some View {
            Capsule().fill(selected ? .white : .clear).frame(width: 3, height: 10).padding(.horizontal, 4)
                .frame(width: 10, height: lane).contentShape(Rectangle())
                .highPriorityGesture(drag(zoom, perSecond, apply))
                .frame(width: width, alignment: alignment)
        }
        return RoundedRectangle(cornerRadius: 6).fill(Color.brand.opacity(selected ? 1 : 0.8))
            .frame(width: width, height: lane)
            .overlay { if width > 70 { Text(String(format: "%.1f×", zoom.scale)).font(.caption).foregroundStyle(.white) } }
            .contentShape(Rectangle())
            .onTapGesture { model.selection = zoom.id }
            .gesture(drag(zoom, perSecond) { model.moveZoom($0, by: $1) })
            .overlay { edge(.leading) { model.resizeZoom($0, start: $1) } }
            .overlay { edge(.trailing) { model.resizeZoom($0, end: $1) } }
            .offset(x: zoom.start * perSecond)
            .accessibilityElement()
            .accessibilityLabel("Zoom from \(clock(zoom.start)) to \(clock(zoom.end))")
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .accessibilityAction { model.selection = zoom.id }
            .accessibilityAdjustableAction { model.moveZoom(zoom, by: $0 == .increment ? 0.5 : -0.5) }
    }

    private func drag(_ zoom: ZoomSegment, _ perSecond: Double, _ apply: @escaping (ZoomSegment, Double) -> Void) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named(space))
            .onChanged {
                if dragged?.id != zoom.id { dragged = zoom; model.selection = zoom.id }
                if let dragged { apply(dragged, $0.translation.width / perSecond) }
            }
            .onEnded { _ in dragged = nil }
    }
}
