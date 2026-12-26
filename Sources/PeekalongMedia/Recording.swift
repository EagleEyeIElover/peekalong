import AVFoundation
import ImageIO
import PeekalongCore

/// A recording on disk: a folder holding `raw.mov`, `events.txt` and `project.json`.
public struct Recording: Sendable {
    public let url: URL
    public var project: Project
    public let log: EventLog
    public let cursor: CursorTrack
    public let duration: Double
    public let size: CGSize

    public static let pathExtension = "peekalong"
    public static var library: URL {
        FileManager.default.urls(for: .moviesDirectory, in: .userDomainMask)[0].appendingPathComponent("Peekalong")
    }
    public var movie: URL { Self.movie(in: url) }
    static func movie(in url: URL) -> URL { url.appendingPathComponent("raw.mov") }
    static func events(in url: URL) -> URL { url.appendingPathComponent("events.txt") }
    static func project(in url: URL) -> URL { url.appendingPathComponent("project.json") }

    public enum LoadError: LocalizedError {
        case noVideo
        public var errorDescription: String? { "This recording has no video in it." }
    }

    /// Opens a recording, planning its zooms the first time.
    public static func load(_ url: URL, saving: Bool = true) async throws -> Recording {
        let asset = AVURLAsset(url: movie(in: url), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw LoadError.noVideo }
        let duration = try await track.load(.timeRange).end.seconds, size = try await track.load(.naturalSize)
        guard duration > 0, size.width > 0 else { throw LoadError.noVideo }
        let log = EventLog(text: (try? String(contentsOf: events(in: url), encoding: .utf8)) ?? "")
        let cursor = CursorTrack(log: log, duration: duration)
        var project = (try? JSONDecoder().decode(Project.self, from: Data(contentsOf: project(in: url))))
            ?? Project(strength: .medium)
        if project.zooms == nil || (project.version < Project.currentVersion && project.hasEditedZooms != true) {
            project.version = Project.currentVersion
            project.zooms = AutoZoom.plan(cursor: cursor, keys: log.keys, duration: duration, strength: project.strength)
        }
        if project.clips == nil {
            project.clips = [project.trim.map { Clip(start: $0.start, end: $0.end) } ?? Clip(start: 0, end: duration)].cleaned(duration: duration)
            project.trim = nil
        }
        let recording = Recording(url: url, project: project, log: log, cursor: cursor, duration: duration, size: size)
        if saving { try recording.save() }
        return recording
    }

    // MARK: Library

    public struct Summary: Identifiable, Sendable {
        public let url: URL
        public let title: String
        public let created: Date
        /// `nil` if the movie can't be read.
        public let duration: Double?
        public let bytes: Int64
        /// When it was last edited, so a thumbnail knows when it is out of date.
        public let modified: Date
        public var id: URL { url }
    }

    static func readProject(_ url: URL) -> Project? {
        try? JSONDecoder().decode(Project.self, from: Data(contentsOf: project(in: url)))
    }

    /// Every recording in the library, newest first.
    public static func all(in library: URL = library) async -> [Summary] {
        let files = (try? FileManager.default.contentsOfDirectory(at: library, includingPropertiesForKeys: nil)) ?? []
        var out: [Summary] = []
        for url in files where url.pathExtension == pathExtension {
            let project = readProject(url), asset = AVURLAsset(url: movie(in: url))
            let duration = try? await asset.load(.duration).seconds
            let values = try? movie(in: url).resourceValues(forKeys: [.fileSizeKey, .creationDateKey])
            let created = project?.created ?? values?.creationDate ?? .distantPast
            out.append(Summary(url: url, title: title(project, created), created: created,
                               duration: duration.flatMap { $0 > 0 ? $0 : nil }, bytes: Int64(values?.fileSize ?? 0),
                               modified: (try? FileManager.default.attributesOfItem(atPath: Self.project(in: url).path)[.modificationDate] as? Date) ?? created))
        }
        return out.sorted { $0.created > $1.created }
    }

    static func title(_ project: Project?, _ created: Date) -> String {
        project?.title ?? created.formatted(date: .abbreviated, time: .shortened)
    }
    public var title: String { Self.title(project, project.created) }

    /// Blank restores the default name.
    public static func rename(_ url: URL, to title: String) throws {
        guard var project = readProject(url) else { throw CocoaError(.fileReadCorruptFile) }
        project.title = clean(title)
        try write(project, to: url)
    }
    public static func clean(_ title: String) -> String? {
        let t = title.trimmingCharacters(in: .whitespacesAndNewlines)
        return t.isEmpty ? nil : String(t.prefix(120))
    }

    /// The opening frame as it will look when saved. Cached until the project changes.
    public static func thumbnail(_ url: URL) async throws -> CGImage {
        let cache = url.appendingPathComponent("thumbnail.jpg")
        func modified(_ u: URL) -> Date? { try? FileManager.default.attributesOfItem(atPath: u.path)[.modificationDate] as? Date }
        if let made = modified(cache), made >= modified(project(in: url)) ?? .distantPast,
           let source = CGImageSourceCreateWithURL(cache as CFURL, nil), let image = CGImageSourceCreateImageAtIndex(source, 0, nil) { return image }
        let recording = try await load(url, saving: false), asset = AVURLAsset(url: recording.movie)
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw LoadError.noVideo }
        let generator = AVAssetImageGenerator(asset: asset)
        generator.videoComposition = recording.composition(track: track.trackID, shortSide: 400)
        let image = try await generator.image(at: CMTime(seconds: recording.clips[0].start, preferredTimescale: 600)).image
        if let file = CGImageDestinationCreateWithURL(cache as CFURL, "public.jpeg" as CFString, 1, nil) {
            CGImageDestinationAddImage(file, image, [kCGImageDestinationLossyCompressionQuality: 0.8] as CFDictionary)
            CGImageDestinationFinalize(file)
        }
        return image
    }

    public func save() throws { try Self.write(project, to: url) }

    static func write(_ project: Project, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(project).write(to: Self.project(in: url), options: .atomic)
    }

    /// The finished video, piece by piece. Never empty.
    public var clips: [Clip] {
        let clips = (project.clips ?? []).cleaned(duration: duration)
        return clips.isEmpty ? [Clip(start: 0, end: duration)] : clips
    }
    public var map: TimeMap { TimeMap(clips) }

    public func replan(_ strength: ZoomStrength) -> [ZoomSegment] {
        AutoZoom.plan(cursor: cursor, keys: log.keys, duration: duration, strength: strength)
    }

    public var scene: Scene {
        Scene(cursor: cursor,
              camera: CameraTrack(cursor: cursor, zooms: project.strength == .off ? [] : project.zooms ?? [], strength: project.strength),
              style: project.style,
              captions: project.hidesCaptions == true ? [] : (project.captions ?? []).sorted { $0.start < $1.start })
    }
}
