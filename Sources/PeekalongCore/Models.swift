import Foundation

public typealias V2 = SIMD2<Double>

public enum ZoomStrength: String, Codable, CaseIterable, Sendable {
    case off, gentle, medium, close

    public var config: ZoomConfig {
        switch self {
        case .off, .medium: ZoomConfig()
        case .gentle: ZoomConfig(scale: 1.4, transition: 1.4)
        case .close: ZoomConfig(scale: 2.3, transition: 1.4)
        }
    }
}

/// Tuning for zoom planning and camera motion. Times are in seconds.
public struct ZoomConfig: Sendable {
    public var scale = 1.8
    /// Time to go fully in or out.
    public var transition = 1.2
    /// Half-width of the pan smoothing window.
    public var panWindow = 0.75
    /// How long after the cursor sets off the middle of the pan happens.
    public var panDelay = 0.15
    /// Cursor positions this close to a screen edge are treated as this far in.
    public var edge = 0.03
    /// The cursor may leave the view for twice this long during a flick.
    public var blink = 0.05
    /// How far the cursor may stray from the middle before the view follows, as a fraction of the view.
    public var slack = 0.16
    /// How long to stay in after the cursor stops, a click or a key press.
    public var hold = 1.2
    /// The least time to stay out between zooms, unless there is a click.
    public var rest = 1.2
    /// The longest zoom without a click.
    public var longest = 7.0

    public init(scale: Double = 1.8, transition: Double = 1.2) {
        self.scale = scale
        self.transition = transition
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
    /// A fixed place to look at, 0...1 from the top left. `nil` follows the cursor.
    public var point: V2?
    /// `false` leaves this zoom out of showcase mode.
    public var showcase: Bool?

    public init(id: UUID = UUID(), start: Double, end: Double, scale: Double, point: V2? = nil) {
        self.point = point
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

public enum CursorStyle: String, Codable, CaseIterable, Sendable {
    case dark, light, coral, dot, ring, hidden
}

public struct Style: Codable, Equatable, Sendable {
    public var frame = FrameStyle.slim
    public var backdrop = Backdrop.dusk
    public var cursor = CursorStyle.dark
    /// 1 is the normal size.
    public var cursorSize = 1.0
    public static let cursorSizes = 0.5...3.0
    public var showcase = Showcase.off
    /// Size of the area left clear, as a fraction of the view.
    public var showcaseSize = 0.5
    public static let showcaseSizes = 0.2...0.9
    public var captions = CaptionLook()

    public init() {}

    /// Older projects lack newer settings, and those should fall back one by one.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        frame = (try? c.decode(FrameStyle.self, forKey: .frame)) ?? frame
        backdrop = (try? c.decode(Backdrop.self, forKey: .backdrop)) ?? backdrop
        cursor = (try? c.decode(CursorStyle.self, forKey: .cursor)) ?? cursor
        showcase = (try? c.decode(Showcase.self, forKey: .showcase)) ?? showcase
        showcaseSize = clamp((try? c.decode(Double.self, forKey: .showcaseSize)) ?? 0.5, 0.2, 0.9)
        captions = (try? c.decode(CaptionLook.self, forKey: .captions)) ?? captions
        cursorSize = clamp((try? c.decode(Double.self, forKey: .cursorSize)) ?? 1, 0.5, 3)
    }
}

/// Everything the user can change. The raw movie and event log are never modified.
public struct Project: Codable, Equatable, Sendable {
    /// Raised when zoom planning changes. Older projects are planned again on opening, unless edited by hand.
    public static let currentVersion = 4
    public var version = Project.currentVersion
    public var created: Date
    public var title: String?
    /// Set once someone adds, moves or removes a zoom.
    public var hasEditedZooms: Bool?
    public var strength: ZoomStrength
    public var style = Style()
    /// `nil` until the recording is first opened; then planned from the event log.
    public var zooms: [ZoomSegment]?
    /// Used before there were clips. Turned into a clip on opening.
    public var trim: Trim?
    /// The finished video, in order. `nil` means the whole recording.
    public var clips: [Clip]?
    public var captions: [Caption]?
    public var hidesCaptions: Bool?

    public init(created: Date = Date(), strength: ZoomStrength, style: Style = Style()) {
        self.created = created
        self.strength = strength
        self.style = style
    }
}
