import Foundation

public typealias V2 = SIMD2<Double>

public enum ZoomStrength: String, Codable, CaseIterable, Sendable {
    case off, gentle, medium, close

    public var config: ZoomConfig {
        switch self {
        case .off, .medium: ZoomConfig()
        case .gentle: ZoomConfig(scale: 1.3, transition: 1.8, panWindow: 0.55, deadZone: 2.0, hold: 1.8)
        case .close: ZoomConfig(scale: 2.0, transition: 1.8, panWindow: 0.55, deadZone: 1.5, hold: 2.2)
        }
    }
}

/// Tuning for zoom planning and camera motion. Times are in seconds.
public struct ZoomConfig: Sendable {
    public var scale = 1.5
    /// Time to go fully in or out.
    public var transition = 1.6
    /// Half-width of the pan smoothing window.
    public var panWindow = 0.5
    /// Larger values keep the cursor nearer the middle of the view.
    public var deadZone = 1.8
    /// How long to stay in after the last activity.
    public var hold = 2.0

    public init(scale: Double = 1.5, transition: Double = 1.6, panWindow: Double = 0.5,
                deadZone: Double = 1.8, hold: Double = 2.0) {
        self.scale = scale
        self.transition = transition
        self.panWindow = panWindow
        self.deadZone = deadZone
        self.hold = hold
    }

    /// Zooming starts this long before a click, so the view has arrived when it happens.
    var lead: Double { 0.75 * transition }
    public var minimumDuration: Double { 2 * transition }
}

public struct ZoomSegment: Codable, Equatable, Identifiable, Sendable {
    public var id: UUID
    public var start: Double
    public var end: Double
    public var scale: Double

    public init(id: UUID = UUID(), start: Double, end: Double, scale: Double) {
        self.id = id
        self.start = start
        self.end = end
        self.scale = scale
    }
}

public struct Trim: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    public init(start: Double, end: Double) { self.start = start; self.end = end }
    public var duration: Double { max(0, end - start) }
}

public enum FrameStyle: String, Codable, CaseIterable, Sendable {
    case none, slim, wide
    /// Margin as a fraction of the recording's shorter side.
    public var margin: Double {
        switch self {
        case .none: 0
        case .slim: 0.05
        case .wide: 0.11
        }
    }
}

public enum Backdrop: String, Codable, CaseIterable, Sendable {
    case dusk, moss, clay, tide, paper, ink

    /// Top-left and bottom-right colours, 0xRRGGBB.
    public var colors: (UInt32, UInt32) {
        switch self {
        case .dusk: (0xF2A65A, 0x8C4A6B)
        case .moss: (0xB9C98A, 0x3F6B52)
        case .clay: (0xE3B79B, 0xA8553A)
        case .tide: (0x9CCFD0, 0x2F6680)
        case .paper: (0xF4F0E6, 0xDDD5C3)
        case .ink: (0x3A3D45, 0x17181C)
        }
    }
}

public struct Style: Codable, Equatable, Sendable {
    public var frame: FrameStyle
    public var backdrop: Backdrop
    public init(frame: FrameStyle = .slim, backdrop: Backdrop = .dusk) {
        self.frame = frame
        self.backdrop = backdrop
    }
}

/// Everything the user can change. The raw movie and event log are never modified.
public struct Project: Codable, Equatable, Sendable {
    public var version = 1
    public var created: Date
    public var strength: ZoomStrength
    public var style = Style()
    /// `nil` until the recording is first opened; then planned from the event log.
    public var zooms: [ZoomSegment]?
    public var trim: Trim?

    public init(created: Date = Date(), strength: ZoomStrength) {
        self.created = created
        self.strength = strength
    }
}
