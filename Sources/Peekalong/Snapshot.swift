#if DEBUG
import AppKit
import PeekalongMedia
import SwiftUI

/// `Peekalong --snapshot <recording> <folder>` draws each screen to a PNG and exits. For checking layout.
@MainActor
enum Snapshot {
    static func take(recorder: Recorder, fixture: URL, into folder: URL) {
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
                write(editor.content, folder.appendingPathComponent("editor\(suffix).png"))
            }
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
