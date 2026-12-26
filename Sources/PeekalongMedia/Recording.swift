import AVFoundation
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
    public static func load(_ url: URL) async throws -> Recording {
        let asset = AVURLAsset(url: movie(in: url), options: [AVURLAssetPreferPreciseDurationAndTimingKey: true])
        guard let track = try await asset.loadTracks(withMediaType: .video).first else { throw LoadError.noVideo }
        let duration = try await track.load(.timeRange).end.seconds, size = try await track.load(.naturalSize)
        guard duration > 0, size.width > 0 else { throw LoadError.noVideo }
        let log = EventLog(text: (try? String(contentsOf: events(in: url), encoding: .utf8)) ?? "")
        let cursor = CursorTrack(log: log, duration: duration)
        var project = (try? JSONDecoder().decode(Project.self, from: Data(contentsOf: project(in: url))))
            ?? Project(strength: .medium)
        if project.zooms == nil {
            project.zooms = AutoZoom.plan(cursor: cursor, keys: log.keys, duration: duration, strength: project.strength)
        }
        let recording = Recording(url: url, project: project, log: log, cursor: cursor, duration: duration, size: size)
        try recording.save()
        return recording
    }

    public func save() throws { try Self.write(project, to: url) }

    static func write(_ project: Project, to url: URL) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(project).write(to: Self.project(in: url), options: .atomic)
    }

    public var trim: Trim {
        guard let t = project.trim else { return Trim(start: 0, end: duration) }
        let start = min(max(0, t.start), duration)
        return Trim(start: start, end: min(max(start, t.end), duration))
    }

    public func replan(_ strength: ZoomStrength) -> [ZoomSegment] {
        AutoZoom.plan(cursor: cursor, keys: log.keys, duration: duration, strength: strength)
    }

    public var scene: Scene {
        Scene(cursor: cursor,
              camera: CameraTrack(cursor: cursor, zooms: project.strength == .off ? [] : project.zooms ?? [], strength: project.strength),
              style: project.style)
    }
}
