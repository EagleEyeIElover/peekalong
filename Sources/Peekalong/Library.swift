import AppKit
import PeekalongMedia
import SwiftUI

@MainActor
final class LibraryModel: ObservableObject {
    @Published private(set) var items: [Recording.Summary] = []
    @Published private(set) var isLoaded = false
    @Published var search = ""
    let open: (URL) -> Void, record: () -> Void
    private let folder: URL, active: () -> URL?, onRename: (URL, String) -> Void, onTrash: (URL) -> Void
    private var task: Task<Void, Never>?

    init(folder: URL = Recording.library, active: @escaping () -> URL? = { nil }, open: @escaping (URL) -> Void = { _ in },
         rename: @escaping (URL, String) -> Void = { _, _ in }, trash: @escaping (URL) -> Void = { _ in }, record: @escaping () -> Void = {}) {
        self.folder = folder
        self.active = active
        self.open = open
        self.record = record
        onRename = rename
        onTrash = trash
    }

    var shown: [Recording.Summary] {
        let words = search.trimmingCharacters(in: .whitespaces)
        return words.isEmpty ? items : items.filter { $0.title.localizedStandardContains(words) }
    }

    func refresh() {
        task?.cancel()
        let folder = folder, active = active()?.lastPathComponent
        task = Task {
            let found = await Task.detached { await Recording.all(in: folder) }.value
            guard !Task.isCancelled else { return }
            items = found.filter { $0.url.lastPathComponent != active }
            isLoaded = true
        }
    }

    func rename(_ item: Recording.Summary, to title: String) { onRename(item.url, title); refresh() }
    func trash(_ item: Recording.Summary) { onTrash(item.url) }
    func showFolder() { NSWorkspace.shared.open(folder) }
}

@MainActor
final class LibraryWindow: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let model: LibraryModel
    private let onClose: () -> Void

    init(model: LibraryModel, onClose: @escaping () -> Void) {
        self.model = model
        self.onClose = onClose
        window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 860, height: 600),
                          styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = "Library"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: LibraryView(model: model).tint(.brand))
        window.contentMinSize = NSSize(width: 520, height: 380)
        window.center()
        window.setFrameAutosaveName("Library")
    }

    var content: NSView { window.contentView! }
    func refresh() { model.refresh() }
    func close() { window.close() }
    func present() {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        window.makeKeyAndOrderFront(nil)
    }
    func windowDidBecomeKey(_ notification: Notification) { model.refresh() }
    func windowWillClose(_ notification: Notification) { onClose() }
}

private struct LibraryView: View {
    @ObservedObject var model: LibraryModel
    @State private var renaming: Recording.Summary?
    @State private var trashing: Recording.Summary?
    @State private var name = ""

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 12) {
                TextField("Search", text: $model.search).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                Spacer()
                Button("Show in Finder") { model.showFolder() }.tint(.primary)
                Button("New Recording") { model.record() }.buttonStyle(.borderedProminent)
            }
            .padding(16)
            Divider()
            if model.shown.isEmpty { empty } else { grid }
        }
        .frame(minWidth: 520, minHeight: 380)
        .background(Color(nsColor: .windowBackgroundColor))
        .alert("Rename Recording", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { item in
            TextField("Name", text: $name)
            Button("Rename") { model.rename(item, to: name) }
            Button("Cancel", role: .cancel) {}
        }
        .confirmationDialog("Move “\(trashing?.title ?? "")” to the Trash?", isPresented: Binding(get: { trashing != nil }, set: { if !$0 { trashing = nil } }),
                            presenting: trashing) { item in
            Button("Move to Trash", role: .destructive) { model.trash(item) }
        } message: { _ in Text("Videos you already saved are not affected.") }
    }

    private var grid: some View {
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 20, alignment: .top)], spacing: 24) {
                ForEach(model.shown) { item in
                    Card(item: item, open: { model.open(item.url) }) { actions(item) }
                }
            }
            .padding(20)
        }
    }

    @ViewBuilder private func actions(_ item: Recording.Summary) -> some View {
        Button("Open") { model.open(item.url) }.disabled(item.duration == nil)
        Button("Rename…") { name = item.title; renaming = item }
        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([item.url]) }
        Divider()
        Button("Move to Trash…") { trashing = item }
    }

    private var empty: some View {
        VStack(spacing: 6) {
            if !model.search.isEmpty {
                Text("No recordings match “\(model.search)”").font(.headline)
            } else if model.isLoaded {
                Text("No recordings yet").font(.headline)
                Text("Everything you record is kept here, ready to edit again.").foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct Card<Actions: View>: View {
    let item: Recording.Summary
    let open: () -> Void
    @ViewBuilder let actions: Actions
    @State private var image: CGImage?
    @State private var hovering = false

    private var details: String {
        guard let duration = item.duration else { return "Can't be opened" }
        return "\(clock(duration.rounded())), \(ByteCountFormatter.string(fromByteCount: item.bytes, countStyle: .file))"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Button(action: open) {
                Color.primary.opacity(0.06)
                    .aspectRatio(16 / 10, contentMode: .fit)
                    .overlay { if let image { Image(decorative: image, scale: 1).resizable().scaledToFill() } }
                    .clipShape(RoundedRectangle(cornerRadius: 8))
                    .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(hovering ? Color.brand : .primary.opacity(0.12), lineWidth: hovering ? 2 : 1))
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .disabled(item.duration == nil)
            .onHover { hovering = $0 }
            .accessibilityLabel("Open \(item.title)")
            HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).fontWeight(.medium).lineLimit(1).truncationMode(.middle)
                    Text(details).font(.callout).monospacedDigit().foregroundStyle(.secondary)
                }
                Spacer(minLength: 0)
                Menu { actions } label: { Image(systemName: "ellipsis") }
                    .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().tint(.primary)
                    .accessibilityLabel("Actions for \(item.title)")
            }
        }
        .contextMenu { actions }
        .task(id: [item.url.path, item.modified.description]) { image = try? await Recording.thumbnail(item.url) }
    }
}
