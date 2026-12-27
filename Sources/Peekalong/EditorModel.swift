import AppKit
@preconcurrency import AVFoundation
import PeekalongCore
import PeekalongMedia

/// Compositions are only marked Sendable from macOS 26. This one is never changed after it is built.
private struct Built: @unchecked Sendable { let composition: AVVideoComposition }

/// Kept apart from the model so that playing doesn't redraw the whole editor.
@MainActor final class Playhead: ObservableObject {
    /// In the finished video's time.
    @Published fileprivate(set) var time = 0.0
}

@MainActor
final class EditorModel: ObservableObject {
    enum Export: Equatable { case none, running(Double), saved(URL), copied, failed(String) }
    enum Transcription: Equatable { case none, working(Double), failed(String) }
    enum Selection: Equatable { case clip(Clip.ID), zoom(ZoomSegment.ID), caption(Caption.ID) }
    enum Tab: String, CaseIterable { case clip, zoom, captions }

    @Published private(set) var recording: Recording
    @Published private(set) var selection: Selection?
    @Published var tab = Tab.clip
    @Published private(set) var isPlaying = false
    /// Frames spread evenly over the original recording.
    @Published private(set) var thumbnails: [Int: CGImage] = [:]
    @Published private(set) var thumbnailCount = 1
    /// Shown over the player while it can't show the right frame itself.
    @Published private(set) var cover: CGImage?
    @Published private(set) var export = Export.none
    @Published private(set) var transcription = Transcription.none
    @Published private var undos: [Project] = []
    @Published private var redos: [Project] = []
    let player = AVPlayer()
    let playhead = Playhead()

    /// What the player is currently showing.
    private var built: Timeline?
    private var original: (asset: AVURLAsset, track: CMPersistentTrackID)?
    private var observer: Any?
    private var refreshTask: Task<Void, Never>?
    private var exportTask: Task<Void, Never>?
    private var transcribeTask: Task<Void, Never>?
    private var coverTask: Task<Void, Never>?
    private var coverTime: Double?
    private var seekTarget: Double?
    private var isSeeking = false
    private var isStale = false
    private var isDragging = false
    private var drags = 0
    /// The clips when a drag began. Each step starts from these, so dragging back undoes what dragging out did.
    private var dragClips: [Clip]?
    private var lastKey: String?
    private var lastChange = Date.distantPast
    /// Clips can be pasted only into the recording they came from.
    private static var clipboard: (recording: URL, clip: Clip)?

    init(_ recording: Recording) {
        self.recording = recording
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(value: 1, timescale: 30), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        refresh()
        Task { await loadThumbnails() }
    }

    private func loadThumbnails() async {
        let asset = AVURLAsset(url: recording.movie, options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try? await asset.loadTracks(withMediaType: .video).first else { return }
        original = (asset, track.trackID)
        let generator = AVAssetImageGenerator(asset: asset)
        generator.maximumSize = CGSize(width: 200, height: 200)
        let count = min(80, max(16, Int(recording.duration))), step = recording.duration / Double(count)
        thumbnailCount = count
        let times = (0..<count).map { CMTime(seconds: (Double($0) + 0.5) * step, preferredTimescale: 600) }
        for await result in generator.images(for: times) {
            if let image = try? result.image { thumbnails[Int(result.requestedTime.seconds / step)] = image }
        }
    }

    func close() {
        if let observer { player.removeTimeObserver(observer) }
        observer = nil
        for task in [refreshTask, exportTask, transcribeTask, coverTask] { task?.cancel() }
        player.replaceCurrentItem(with: nil)
        try? recording.save()
    }

    // MARK: Playback

    var clips: [Clip] { recording.clips }
    var map: TimeMap { recording.map }
    /// How much time the timeline shows. After a trim it leaves some room to pull the end back out.
    var span: Double { let used = map.duration; return max(used, min(recording.duration, max(used * 1.25, recording.duration * 0.3)), 0.1) }
    var zooms: [ZoomSegment] { recording.project.zooms ?? [] }
    var captions: [Caption] { recording.project.captions ?? [] }
    var time: Double { playhead.time }
    /// The playhead in the original recording's time.
    private var sourceTime: Double { map.source(at: time) }

    private func tick(_ t: Double) {
        guard isPlaying, let end = built?.map.duration else { return }
        playhead.time = min(t, end)
        if t >= end - 0.02 { pause() }
    }

    func pause() { player.pause(); isPlaying = false }

    func togglePlay() {
        if isPlaying { return pause() }
        if time >= map.duration - 0.05 { seek(0) }
        isPlaying = true
        player.play()
    }

    /// Runs one seek at a time and always finishes on the latest request, so scrubbing stays responsive.
    func seek(_ t: Double) {
        playhead.time = min(max(0, t), map.duration)
        seekTarget = playhead.time
        guard !isSeeking else { return }
        isSeeking = true
        Task {
            while let target = seekTarget {
                seekTarget = nil
                await player.seek(to: CMTime(seconds: min(target, max(0, (built?.map.duration ?? target) - 0.01)), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
            }
            isSeeking = false
        }
    }

    // MARK: Selecting

    func select(_ next: Selection?) {
        NSApp.keyWindow?.makeFirstResponder(nil) // stop typing in a caption
        selection = next
        switch next {
        case .clip: tab = .clip
        case .zoom: tab = .zoom
        case .caption: tab = .captions
        case nil: break
        }
    }
    var selectedClip: Clip? { if case .clip(let id) = selection { clips.first { $0.id == id } } else { nil } }
    var selectedZoom: ZoomSegment? { if case .zoom(let id) = selection { zooms.first { $0.id == id } } else { nil } }
    var selectedCaption: Caption? { if case .caption(let id) = selection { captions.first { $0.id == id } } else { nil } }

    // MARK: Changing and undoing

    /// Changes with the same key in quick succession, or within one drag, count as one step to undo.
    private func change(_ key: String? = nil, _ edit: (inout Project) -> Void) {
        var next = recording
        edit(&next.project)
        guard next.project != recording.project else { return }
        let key = isDragging ? "drag \(drags)" : key
        if key == nil || key != lastKey || (!isDragging && Date().timeIntervalSince(lastChange) > 1) {
            undos.append(recording.project)
            if undos.count > 100 { undos.removeFirst() }
        }
        redos = []
        lastKey = key
        lastChange = Date()
        apply(next)
    }

    private func apply(_ next: Recording) {
        if next.clips != recording.clips { pause() }
        recording = next
        if case .running = export {} else { export = .none }
        refresh()
    }

    var canUndo: Bool { !undos.isEmpty }
    var canRedo: Bool { !redos.isEmpty }
    func undo() { step(from: &undos, to: &redos) }
    func redo() { step(from: &redos, to: &undos) }
    private func step(from: inout [Project], to: inout [Project]) {
        guard !isDragging, var project = from.popLast() else { return }
        to.append(recording.project)
        project.title = recording.project.title // renaming happens in the library, not here
        lastKey = nil
        var next = recording
        next.project = project
        apply(next)
        seek(time)
    }

    func beginDrag() { guard !isDragging else { return }; pause(); drags += 1; isDragging = true; dragClips = clips }
    func endDrag() { guard isDragging else { return }; isDragging = false; dragClips = nil; refresh() }

    /// One rebuild at a time, always ending on the latest edit, so the preview keeps up with a drag.
    private func refresh() {
        isStale = true
        guard refreshTask == nil else { return }
        refreshTask = Task {
            while isStale, !Task.isCancelled {
                isStale = false
                let now = recording
                if let built, built.map.clips.joined == now.clips.joined {
                    let composition = await Task.detached { Built(composition: now.composition(track: built.videoTrack, shortSide: 1000, map: built.map)) }.value.composition
                    guard !Task.isCancelled else { return }
                    player.currentItem?.videoComposition = composition
                    if !isDragging, cover != nil {
                        // Trimmed and put back: the player never moved, so catch it up before showing it again.
                        await player.seek(to: CMTime(seconds: min(time, max(0, built.map.duration - 0.01)), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
                        guard !Task.isCancelled else { return }
                        if !isDragging { clearCover() }
                    }
                } else if !isDragging { await rebuild(now) }
                try? await Task.sleep(for: .milliseconds(40))
                if !isStale, !Task.isCancelled { try? now.save() }
            }
            refreshTask = nil
        }
    }

    /// Clips changed, so the player needs a new movie. A still of the right frame hides the swap.
    private func rebuild(_ now: Recording) async {
        guard let timeline = try? await now.timeline() else { return }
        let composition = await Task.detached { Built(composition: now.composition(track: timeline.videoTrack, shortSide: 1000, map: timeline.map)) }.value.composition
        let at = CMTime(seconds: min(time, max(0, timeline.map.duration - 0.01)), preferredTimescale: 600)
        let generator = AVAssetImageGenerator(asset: timeline.asset)
        generator.videoComposition = composition
        generator.requestedTimeToleranceBefore = .zero
        generator.requestedTimeToleranceAfter = .zero
        let still = try? await generator.image(at: at).image
        guard !Task.isCancelled else { return }
        clearCover()
        cover = still
        let item = AVPlayerItem(asset: timeline.asset)
        item.audioTimePitchAlgorithm = .spectral
        item.videoComposition = composition
        built = timeline
        player.replaceCurrentItem(with: item)
        for _ in 0..<100 where item.status == .unknown { try? await Task.sleep(for: .milliseconds(10)) }
        await player.seek(to: at, toleranceBefore: .zero, toleranceAfter: .zero)
        try? await Task.sleep(for: .milliseconds(80))
        guard !Task.isCancelled else { return }
        cover = nil
        if isPlaying { player.play() }
    }

    private func clearCover() { coverTask?.cancel(); coverTask = nil; coverTime = nil; cover = nil }

    /// Shows a moment of the original recording, which may not be in the finished video.
    private func showCover(at source: Double) {
        coverTime = source
        guard coverTask == nil, let original else { return }
        coverTask = Task {
            let now = recording
            let generator = AVAssetImageGenerator(asset: original.asset)
            generator.videoComposition = await Task.detached { Built(composition: now.composition(track: original.track, shortSide: 700)) }.value.composition
            generator.requestedTimeToleranceBefore = .zero
            generator.requestedTimeToleranceAfter = .zero
            while let t = coverTime, !Task.isCancelled {
                coverTime = nil
                let image = try? await generator.image(at: CMTime(seconds: min(t, now.duration - 0.02), preferredTimescale: 600)).image
                if let image, !Task.isCancelled { cover = image }
            }
            if !Task.isCancelled { coverTask = nil }
        }
    }

    // MARK: Clips

    private func editClips(_ edit: (inout [Clip]) -> Void) {
        var next = clips
        edit(&next)
        guard !next.isEmpty else { return }
        change { $0.clips = next }
    }

    var canSplit: Bool { var c = clips; return c.split(at: time) != nil }
    func split() {
        var next = clips
        guard let right = next.split(at: time) else { return }
        change { $0.clips = next }
        select(.clip(right))
    }

    func trimClip(_ clip: Clip, start: Double? = nil, end: Double? = nil) {
        editClips { $0 = dragClips ?? $0; $0.trim(clip.id, start: start, end: end, duration: recording.duration) }
        guard let i = clips.firstIndex(where: { $0.id == clip.id }) else { return }
        playhead.time = start != nil ? map.starts[i] : max(0, map.starts[i + 1] - 0.02)
        if isDragging { showCover(at: start != nil ? clips[i].start : clips[i].end - 0.02 * clips[i].speed) } else { seek(time) }
    }

    /// Drops everything before, or after, the playhead in the clip under it.
    func trimToPlayhead(start: Bool) {
        guard canSplit, let i = map.index(at: time) else { return }
        let at = sourceTime, clip = clips[i]
        select(.clip(clip.id))
        if start { trimClip(clip, start: at) } else { trimClip(clip, end: at) }
    }

    func moveClip(_ id: Clip.ID, to target: Int) {
        editClips { $0.move(id, to: target) }
        if let i = clips.firstIndex(where: { $0.id == id }) { seek(map.starts[i]) }
    }

    func setSpeed(_ speed: Double) {
        guard let clip = selectedClip, let i = clips.firstIndex(of: clip) else { return }
        let inside = sourceTime
        editClips { $0[i].speed = speed }
        seek(clip.start...clip.end ~= inside ? map.starts[i] + (inside - clip.start) / speed : map.starts[i])
    }
    func setMuted(_ muted: Bool) {
        guard let clip = selectedClip, let i = clips.firstIndex(of: clip) else { return }
        editClips { $0[i].isMuted = muted }
    }

    var canPaste: Bool { Self.clipboard?.recording == recording.url }
    var canDelete: Bool { selectedClip != nil ? clips.count > 1 : selectedZoom != nil || selectedCaption != nil }

    func copyClip() {
        guard let clip = selectedClip else { return }
        Self.clipboard = (recording.url, clip)
        objectWillChange.send() // Paste may now be possible
    }
    func cutClip() {
        guard selectedClip != nil, canDelete else { return }
        copyClip()
        deleteSelected()
    }
    /// Pastes at the playhead, dividing the clip there if need be.
    func paste() {
        guard canPaste, let copy = Self.clipboard?.clip.duplicated() else { return }
        insert(copy, at: time)
    }
    func duplicate() {
        guard let clip = selectedClip, let i = clips.firstIndex(of: clip) else { return }
        insert(clip.duplicated(), at: map.starts[i + 1])
    }
    private func insert(_ clip: Clip, at t: Double) {
        var next = clips
        let index: Int
        if let right = next.split(at: t) { index = next.firstIndex { $0.id == right }! } else {
            // Too close to a cut to divide, so use the nearer edge.
            let starts = map.starts
            index = starts.indices.min { abs(starts[$0] - t) < abs(starts[$1] - t) }!
        }
        next.insert(clip, at: index)
        change { $0.clips = next }
        select(.clip(clip.id))
        seek(map.starts[index])
    }

    func deleteSelected() {
        guard canDelete else { return }
        if let clip = selectedClip, let i = clips.firstIndex(of: clip) {
            let at = map.starts[i]
            editClips { $0.remove(at: i) }
            // Select what slid into its place, so several can be deleted in a row.
            selection = .clip(clips[min(i, clips.count - 1)].id)
            seek(at)
        } else if let zoom = selectedZoom {
            change { $0.zooms?.removeAll { $0.id == zoom.id }; $0.hasEditedZooms = true }
            selection = nil
        } else if let caption = selectedCaption { deleteCaption(caption.id) }
    }

    // MARK: Look

    /// Look settings carry over to the next recording.
    private func restyle(_ key: String, _ edit: (inout Style) -> Void) {
        change(key) { edit(&$0.style) }
        SavedStyle.current = recording.project.style
    }
    func set<Value>(_ path: WritableKeyPath<Style, Value>, _ value: Value) { restyle("\(path)") { $0[keyPath: path] = value } }

    /// Not something to undo here: the library shows the same name.
    func rename(_ title: String) {
        recording.project.title = Recording.clean(title)
        refresh()
    }

    // MARK: Zooms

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
        if selectedZoom != nil { selection = nil }
        change { $0.zooms = planned; $0.hasEditedZooms = nil }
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

    private func update(_ id: ZoomSegment.ID, key: String? = nil, _ edit: (inout ZoomSegment) -> Void) {
        change(key) { p in
            guard let i = p.zooms?.firstIndex(where: { $0.id == id }) else { return }
            edit(&p.zooms![i])
            p.hasEditedZooms = true
        }
    }
    static let scales = 1.1...4.0
    func setScale(_ scale: Double) { if let z = selectedZoom { update(z.id, key: "scale") { $0.scale = scale } } }
    func setInShowcase(_ included: Bool) { if let z = selectedZoom { update(z.id) { $0.showcase = included ? nil : false } } }
    /// Fixed zooms start out looking where the cursor is.
    func setFixed(_ fixed: Bool) {
        guard let z = selectedZoom else { return }
        let middle = (z.start + z.end) / 2, spot = recording.cursor.sample(at: middle)?.point ?? V2(0.5, 0.5)
        update(z.id) { $0.point = fixed ? spot : nil }
    }

    /// A click on the preview, 0...1 from the top left: aims a fixed zoom, or plays.
    func clickedPreview(_ p: V2) {
        if let z = selectedZoom, z.point != nil {
            if let spot = recording.locate(p, at: sourceTime) { update(z.id) { $0.point = spot } }
        } else { togglePlay() }
    }

    /// The gap at the playhead, if a zoom fits in it.
    private var gap: ClosedRange<Double>? {
        let at = sourceTime
        guard recording.project.strength != .off, !zooms.contains(where: { $0.start <= at && at < $0.end }) else { return nil }
        let low = zooms.last { $0.end <= at }?.end ?? 0, high = zooms.first { $0.start > at }?.start ?? recording.duration
        return high - low >= minimum ? low...high : nil
    }
    var canAddZoom: Bool { gap != nil }

    func addZoom() {
        guard let gap else { return }
        let length = min(max(minimum, 4), gap.upperBound - gap.lowerBound)
        let start = max(gap.lowerBound, min(sourceTime - minimum / 4, gap.upperBound - length))
        let zoom = ZoomSegment(start: start, end: start + length, scale: recording.project.strength.config.scale)
        change { $0.zooms = ((($0.zooms ?? []) + [zoom]).sorted { $0.start < $1.start }); $0.hasEditedZooms = true }
        select(.zoom(zoom.id))
    }

    // MARK: Captions

    func transcribe(_ language: Locale) {
        guard transcribeTask == nil else { return }
        transcription = .working(0)
        let recording = recording
        transcribeTask = Task {
            do {
                let found = try await Transcriber.captions(for: recording, language: language) { p in
                    Task { @MainActor [weak self] in if case .working = self?.transcription { self?.transcription = .working(p) } }
                }
                try Task.checkCancellation()
                change { $0.captions = found; $0.hidesCaptions = nil }
                transcription = .none
            } catch {
                transcription = Task.isCancelled ? .none : .failed(error.localizedDescription)
            }
            transcribeTask = nil
        }
    }
    func cancelTranscription() { transcribeTask?.cancel() }
    func setShowsCaptions(_ shown: Bool) { change { $0.hidesCaptions = shown ? nil : true } }
    /// Rewords from the caption as it was before typing began, so half-typed words don't disturb its timing.
    func setCaption(_ original: Caption, text: String) {
        var next = original
        next.setText(text)
        change("caption \(original.id)") { p in
            if let i = p.captions?.firstIndex(where: { $0.id == original.id }) { p.captions![i] = next }
        }
    }
    func deleteCaption(_ id: Caption.ID) {
        change { $0.captions?.removeAll { $0.id == id } }
        if selection == .caption(id) { selection = nil }
    }
    func goTo(_ caption: Caption) {
        if let span = map.spans(from: caption.start, to: caption.end).first { pause(); seek(span.start + 0.01) }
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

    func copyVideo() {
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
        pause()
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
