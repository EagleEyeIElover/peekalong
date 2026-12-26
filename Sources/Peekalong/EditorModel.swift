import AppKit
@preconcurrency import AVFoundation
import PeekalongCore
import PeekalongMedia

/// Compositions are only marked Sendable from macOS 26. This one is never changed after it is built.
private struct Built: @unchecked Sendable { let composition: AVVideoComposition }

@MainActor
final class EditorModel: ObservableObject {
    enum Export: Equatable { case none, running(Double), saved(URL), copied, failed(String) }

    @Published private(set) var recording: Recording
    @Published var selection: ZoomSegment.ID?
    @Published private(set) var time = 0.0
    @Published private(set) var isPlaying = false
    @Published private(set) var thumbnails: [CGImage] = []
    @Published private(set) var export = Export.none
    let player = AVPlayer()

    private var trackID: CMPersistentTrackID?
    private var observer: Any?
    private var refreshTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var seekTarget: Double?
    private var isSeeking = false
    private var isStale = false

    init(_ recording: Recording) {
        self.recording = recording
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        Task { await load() }
    }

    private func load() async {
        let asset = AVURLAsset(url: recording.movie, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return }
        trackID = track.trackID
        let item = AVPlayerItem(asset: asset)
        item.videoComposition = recording.composition(track: track.trackID, shortSide: 1000)
        player.replaceCurrentItem(with: item)
        seek(trim.start)

        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 240, height: 240)
        let step = recording.duration / 14
        let times = (0..<14).map { CMTime(seconds: (Double($0) + 0.5) * step, preferredTimescale: 600) }
        for await result in generator.images(for: times) { if let image = try? result.image { thumbnails.append(image) } }
    }

    func close() {
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        player.replaceCurrentItem(with: nil)
        exportTask?.cancel()
        refreshTask?.cancel()
        try? recording.save()
    }

    // MARK: Playback

    var trim: Trim { recording.trim }
    var zooms: [ZoomSegment] { recording.project.zooms ?? [] }

    private func tick(_ t: Double) {
        guard isPlaying else { return }
        time = t
        if t >= trim.end - 0.02 { player.pause(); isPlaying = false }
    }

    func togglePlay() {
        if isPlaying { player.pause(); isPlaying = false; return }
        if time < trim.start || time >= trim.end - 0.05 { seek(trim.start) }
        isPlaying = true
        player.play()
    }

    /// Runs one seek at a time and always finishes on the latest request, so scrubbing stays responsive.
    func seek(_ t: Double) {
        time = min(max(0, t), recording.duration)
        seekTarget = time
        guard !isSeeking else { return }
        isSeeking = true
        Task {
            while let target = seekTarget {
                seekTarget = nil
                await player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            isSeeking = false
        }
    }

    // MARK: Editing

    private func change(_ edit: (inout Project) -> Void) {
        var next = recording
        edit(&next.project)
        guard next.project != recording.project else { return }
        recording = next
        if case .running = export {} else { export = .none }
        isStale = true
        guard refreshTask == nil else { return }
        // One rebuild at a time, always ending on the latest edit, so the preview keeps up with a drag.
        refreshTask = Task {
            while isStale, !Task.isCancelled, let trackID {
                isStale = false
                let now = recording
                let composition = await Task.detached { Built(composition: now.composition(track: trackID, shortSide: 1000)) }.value.composition
                guard !Task.isCancelled else { return }
                player.currentItem?.videoComposition = composition
                try? await Task.sleep(for: .milliseconds(40))
                if !isStale { try? now.save() }
            }
            refreshTask = nil
        }
    }

    /// Look settings carry over to the next recording.
    private func restyle(_ edit: (inout Style) -> Void) {
        change { edit(&$0.style) }
        SavedStyle.current = recording.project.style
    }
    func setCursor(_ v: CursorStyle) { restyle { $0.cursor = v } }
    func setCursorSize(_ v: Double) { restyle { $0.cursorSize = v } }
    func rename(_ title: String) { change { $0.title = Recording.clean(title) } }

    func setFrame(_ v: FrameStyle) { restyle { $0.frame = v } }
    func setBackdrop(_ v: Backdrop) { restyle { $0.backdrop = v } }

    func setStrength(_ v: ZoomStrength) {
        let planned = zooms.isEmpty ? recording.replan(v) : nil
        change {
            $0.strength = v
            guard v != .off else { return } // keep the zooms, so turning zoom back on restores them
            $0.zooms = planned ?? $0.zooms?.map { z in var z = z; z.scale = v.config.scale; return z }
        }
    }

    func resetZooms() {
        let planned = recording.replan(recording.project.strength)
        selection = nil
        change { $0.zooms = planned; $0.hasEditedZooms = nil }
    }

    func setTrim(start: Double? = nil, end: Double? = nil) {
        var t = trim
        if let start { t.start = min(max(0, start), t.end - 0.5) }
        if let end { t.end = max(min(recording.duration, end), t.start + 0.5) }
        guard recording.duration > 0.5 else { return }
        change { $0.trim = t }
        seek(start != nil ? t.start : t.end)
    }

    private var minimum: Double { recording.project.strength.config.minimumDuration }

    /// Free space around a zoom, between its neighbours.
    private func room(around id: ZoomSegment.ID) -> ClosedRange<Double>? {
        guard let i = zooms.firstIndex(where: { $0.id == id }) else { return nil }
        let low = i > 0 ? zooms[i - 1].end : 0, high = i + 1 < zooms.count ? zooms[i + 1].start : recording.duration
        return low...max(low, high)
    }

    func moveZoom(_ original: ZoomSegment, by delta: Double) {
        guard let room = room(around: original.id) else { return }
        let length = original.end - original.start
        let start = max(room.lowerBound, min(original.start + delta, room.upperBound - length))
        update(original.id) { $0.start = start; $0.end = start + length }
    }

    func resizeZoom(_ original: ZoomSegment, start delta: Double = 0, end endDelta: Double = 0) {
        guard let room = room(around: original.id) else { return }
        let shortest = min(minimum, original.end - original.start)
        update(original.id) {
            if delta != 0 { $0.start = max(room.lowerBound, min(original.start + delta, original.end - shortest)) }
            if endDelta != 0 { $0.end = min(room.upperBound, max(original.end + endDelta, original.start + shortest)) }
        }
    }

    private func update(_ id: ZoomSegment.ID, _ edit: (inout ZoomSegment) -> Void) {
        change { p in
            guard let i = p.zooms?.firstIndex(where: { $0.id == id }) else { return }
            edit(&p.zooms![i])
            p.hasEditedZooms = true
        }
    }

    /// The gap at the playhead, if a zoom fits in it.
    private var gap: ClosedRange<Double>? {
        guard recording.project.strength != .off, !zooms.contains(where: { $0.start <= time && time < $0.end }) else { return nil }
        let low = zooms.last { $0.end <= time }?.end ?? 0, high = zooms.first { $0.start > time }?.start ?? recording.duration
        return high - low >= minimum ? low...high : nil
    }
    var canAddZoom: Bool { gap != nil }

    func addZoom() {
        guard let gap else { return }
        let length = min(max(minimum, 4), gap.upperBound - gap.lowerBound)
        let start = max(gap.lowerBound, min(time - minimum / 4, gap.upperBound - length))
        let zoom = ZoomSegment(start: start, end: start + length, scale: recording.project.strength.config.scale)
        change { $0.zooms = ((($0.zooms ?? []) + [zoom]).sorted { $0.start < $1.start }); $0.hasEditedZooms = true }
        selection = zoom.id
    }

    func removeSelected() {
        guard let selection else { return }
        change { $0.zooms?.removeAll { $0.id == selection }; $0.hasEditedZooms = true }
        self.selection = nil
    }

    // MARK: Saving

    private var fileName: String {
        let name = recording.project.title ?? "Recording " + recording.url.deletingPathExtension().lastPathComponent
        return name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: ".")
    }

    func save(_ size: ExportSize) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Movie]
        panel.nameFieldStringValue = fileName
        panel.directoryURL = FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask).first
        guard panel.runModal() == .OK, let url = panel.url else { return }
        run(to: url, size: size) { .saved(url) }
    }

    func copy() {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("Peekalong")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let url = folder.appendingPathComponent("\(fileName).mp4")
        run(to: url, size: .hd) {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.writeObjects([url as NSURL])
            return .copied
        }
    }

    private func run(to url: URL, size: ExportSize, then done: @escaping @MainActor () -> Export) {
        player.pause()
        isPlaying = false
        export = .running(0)
        let recording = recording
        exportTask = Task {
            do {
                try await Exporter.export(recording, to: url, size: size) { p in
                    Task { @MainActor [weak self] in if case .running = self?.export { self?.export = .running(p) } }
                }
                export = done()
            } catch is CancellationError { export = .none } catch { export = .failed(error.localizedDescription) }
        }
    }

    func cancelExport() { exportTask?.cancel() }
}

enum SavedStyle {
    static var current: Style {
        get { UserDefaults.standard.data(forKey: "style").flatMap { try? JSONDecoder().decode(Style.self, from: $0) } ?? Style() }
        set { UserDefaults.standard.set(try? JSONEncoder().encode(newValue), forKey: "style") }
    }
}
