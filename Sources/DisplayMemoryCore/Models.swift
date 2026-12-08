import Foundation

/// A rectangle in points. Global rectangles use the macOS "top-left of the main
/// display is 0,0" convention shared by Accessibility and CoreGraphics windows.
public struct Rect: Codable, Equatable, Sendable {
    public var x: Double
    public var y: Double
    public var w: Double
    public var h: Double

    public init(x: Double, y: Double, w: Double, h: Double) {
        self.x = x; self.y = y; self.w = w; self.h = h
    }

    public var midX: Double { x + w / 2 }
    public var midY: Double { y + h / 2 }

    public func contains(px: Double, py: Double) -> Bool {
        px >= x && px < x + w && py >= y && py < y + h
    }

    public func intersectionArea(_ o: Rect) -> Double {
        let ix = max(0, min(x + w, o.x + o.w) - max(x, o.x))
        let iy = max(0, min(y + h, o.y + o.h) - max(y, o.y))
        return ix * iy
    }

    public func isClose(to o: Rect, tolerance: Double = 3) -> Bool {
        abs(x - o.x) <= tolerance && abs(y - o.y) <= tolerance
            && abs(w - o.w) <= tolerance && abs(h - o.h) <= tolerance
    }
}

public struct DisplayInfo: Codable, Hashable, Sendable {
    public var uuid: String
    public var name: String
    public var isBuiltin: Bool

    public init(uuid: String, name: String, isBuiltin: Bool) {
        self.uuid = uuid; self.name = name; self.isBuiltin = isBuiltin
    }
}

public struct DisplayModeSpec: Codable, Equatable, Sendable {
    public var width: Int
    public var height: Int
    public var pixelWidth: Int
    public var pixelHeight: Int
    public var refresh: Double

    public init(width: Int, height: Int, pixelWidth: Int, pixelHeight: Int, refresh: Double) {
        self.width = width; self.height = height
        self.pixelWidth = pixelWidth; self.pixelHeight = pixelHeight
        self.refresh = refresh
    }

    public func sameResolution(as o: DisplayModeSpec) -> Bool {
        width == o.width && height == o.height
            && pixelWidth == o.pixelWidth && pixelHeight == o.pixelHeight
    }
}

/// Resolution and position of one display inside a setup.
public struct DisplayConfig: Codable, Equatable, Sendable {
    public var uuid: String
    public var mode: DisplayModeSpec
    public var originX: Int
    public var originY: Int
    public var isMain: Bool

    public init(uuid: String, mode: DisplayModeSpec, originX: Int, originY: Int, isMain: Bool) {
        self.uuid = uuid; self.mode = mode
        self.originX = originX; self.originY = originY; self.isMain = isMain
    }
}

/// A window that existed the last time this setup was stable.
/// No window titles are stored, only the browser profile name when there is one.
public struct SavedWindow: Codable, Equatable, Sendable {
    public var windowID: UInt32
    public var bundleID: String
    public var profile: String?
    public var displayUUID: String
    /// Frame relative to the top-left of its display.
    public var rel: Rect
    public var displayW: Double
    public var displayH: Double

    public init(windowID: UInt32, bundleID: String, profile: String?, displayUUID: String,
                rel: Rect, displayW: Double, displayH: Double) {
        self.windowID = windowID; self.bundleID = bundleID; self.profile = profile
        self.displayUUID = displayUUID; self.rel = rel
        self.displayW = displayW; self.displayH = displayH
    }
}

/// Where an app (and browser profile) last had a window on this setup, kept
/// after that window closes so a new window can take its place.
public struct AppSpot: Codable, Equatable, Sendable {
    public var bundleID: String
    public var profile: String?
    public var displayUUID: String
    public var rel: Rect
    public var displayW: Double
    public var displayH: Double
    public var lastSeen: Date

    public init(bundleID: String, profile: String?, displayUUID: String, rel: Rect,
                displayW: Double, displayH: Double, lastSeen: Date) {
        self.bundleID = bundleID; self.profile = profile; self.displayUUID = displayUUID
        self.rel = rel; self.displayW = displayW; self.displayH = displayH
        self.lastSeen = lastSeen
    }
}

/// Everything remembered about one combination of displays.
public struct Setup: Codable, Equatable, Sendable {
    public var key: String
    public var displays: [DisplayInfo]
    public var windows: [SavedWindow]
    public var spots: [AppSpot]
    public var configs: [DisplayConfig]
    public var lastSeen: Date

    public init(key: String, displays: [DisplayInfo], windows: [SavedWindow] = [],
                spots: [AppSpot] = [], configs: [DisplayConfig] = [], lastSeen: Date) {
        self.key = key; self.displays = displays; self.windows = windows
        self.spots = spots; self.configs = configs; self.lastSeen = lastSeen
    }

    public var title: String {
        let names = displays.sorted { $0.isBuiltin && !$1.isBuiltin }.map(\.name)
        return names.isEmpty ? "Unknown setup" : names.joined(separator: " + ")
    }
}

/// A display as it is right now.
public struct DisplayFrame: Equatable, Sendable {
    public var uuid: String
    public var frame: Rect
    /// The part of the display windows can use: without the menu bar and Dock.
    public var usable: Rect?

    public init(uuid: String, frame: Rect, usable: Rect? = nil) {
        self.uuid = uuid; self.frame = frame; self.usable = usable
    }
}

/// A window the Accessibility API can see right now (current desktop).
public struct LiveWindow: Equatable, Sendable {
    public var windowID: UInt32
    public var bundleID: String
    public var profile: String?
    public var frame: Rect

    public init(windowID: UInt32, bundleID: String, profile: String?, frame: Rect) {
        self.windowID = windowID; self.bundleID = bundleID
        self.profile = profile; self.frame = frame
    }
}

/// A window known to the window server, on any desktop.
public struct ServerWindow: Equatable, Sendable {
    public var bundleID: String
    public var frame: Rect

    public init(bundleID: String, frame: Rect) {
        self.bundleID = bundleID; self.frame = frame
    }
}
