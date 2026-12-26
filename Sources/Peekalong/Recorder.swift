import AppKit
import AVFoundation
import PeekalongCore
import PeekalongMedia
import ScreenCaptureKit
import SwiftUI

@MainActor
final class Recorder: ObservableObject {
    enum State: Equatable {
        case idle, starting, recording(Date), saving
        var isBusy: Bool { self != .idle }
    }
    struct Choice: Identifiable, Hashable {
        var source: CaptureOptions.Source
        var name: String
        var id: CaptureOptions.Source { source }
    }

    @Published private(set) var state = State.idle
    @Published var message: String?
    @Published private(set) var displays: [Choice] = []
    @Published private(set) var windows: [Choice] = []
    @Published private(set) var allowed = CGPreflightScreenCaptureAccess()
    @Published private(set) var recent: [URL] = []
    @Published var source: CaptureOptions.Source = .display(CGMainDisplayID())
    @AppStorage("strength") var strength = ZoomStrength.medium
    @AppStorage("microphone") var microphone = false
    @AppStorage("systemAudio") var systemAudio = true

    var onFinished: (URL) -> Void = { _ in }
    var openRecording: (URL) -> Void = { _ in }
    private var engine: CaptureEngine?
    private var timer: Timer?

    var sourceName: String { (displays + windows).first { $0.source == source }?.name ?? "This display" }

    func refresh() {
        allowed = CGPreflightScreenCaptureAccess()
        let files = (try? FileManager.default.contentsOfDirectory(at: Recording.library, includingPropertiesForKeys: nil)) ?? []
        recent = Array(files.filter { $0.pathExtension == Recording.pathExtension }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }.prefix(8))
        displays = NSScreen.screens.compactMap { screen in
            guard let id = screen.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? CGDirectDisplayID else { return nil }
            return Choice(source: .display(id), name: screen.localizedName)
        }
        guard allowed else { return }
        Task {
            guard let content = try? await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true) else { return }
            windows = content.windows.compactMap { w in
                guard w.windowLayer == 0, w.frame.width >= 160, w.frame.height >= 120, let app = w.owningApplication,
                      app.processID != getpid(), !app.applicationName.isEmpty else { return nil }
                let title = (w.title ?? "").isEmpty ? app.applicationName : "\(app.applicationName): \(w.title!)"
                return Choice(source: .window(w.windowID), name: title.count > 60 ? title.prefix(59) + "…" : title)
            }
            if !(displays + windows).contains(where: { $0.source == source }) { source = .display(CGMainDisplayID()) }
        }
    }

    #if DEBUG
    func pretendAllowed() { allowed = true }
    #endif

    func requestAccess() {
        // The first call shows the system prompt; after that only System Settings can change it.
        if !CGRequestScreenCaptureAccess(),
           let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture") {
            NSWorkspace.shared.open(url)
        }
        refresh()
    }

    /// macOS applies a new screen permission only to a fresh process.
    func relaunch() {
        let options = NSWorkspace.OpenConfiguration()
        options.createsNewApplicationInstance = true
        NSWorkspace.shared.openApplication(at: Bundle.main.bundleURL, configuration: options) { _, _ in
            DispatchQueue.main.async { NSApp.terminate(nil) }
        }
    }

    func start() async {
        guard state == .idle else { return }
        message = nil
        state = .starting
        do {
            guard CGPreflightScreenCaptureAccess() else { allowed = false; throw Problem("Allow screen recording first.") }
            if microphone, await !AVCaptureDevice.requestAccess(for: .audio) {
                throw Problem("Microphone access is off. Turn it on in System Settings under Privacy & Security, or switch the microphone off here.")
            }
            let engine = CaptureEngine(options: CaptureOptions(source: source, strength: strength, systemAudio: systemAudio, microphone: microphone))
            engine.onInterrupted = { [weak self] in Task { @MainActor in await self?.stop(interrupted: true) } }
            try await engine.start()
            self.engine = engine
            let since = Date()
            state = .recording(since)
            timer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
                MainActor.assumeIsolated { if case .recording = self?.state { self?.state = .recording(since) } }
            }
        } catch {
            message = error.localizedDescription
            state = .idle
        }
    }

    func stop(interrupted: Bool = false) async {
        guard case .recording = state, let engine else { return }
        timer?.invalidate()
        state = .saving
        do {
            try await engine.stop()
            if interrupted { message = "Recording stopped because the source went away. Everything up to then was saved." }
            finish()
            onFinished(engine.folder)
        } catch {
            message = "Couldn't finish the recording. \(error.localizedDescription)"
            finish()
        }
    }

    private func finish() {
        engine = nil
        state = .idle
        refresh()
    }
}

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
