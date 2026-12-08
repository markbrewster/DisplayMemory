import Foundation

/// Pure functions that decide where windows belong. Nothing here touches the
/// system, so all of it is unit tested.
public enum Layout {
    public static let spotsPerApp = 4
    public static let maxSpots = 300

    /// Identifies a combination of displays regardless of plug order.
    public static func setupKey(_ uuids: [String]) -> String {
        uuids.sorted().joined(separator: "+")
    }

    // MARK: Browser profiles

    private static let chromiumNames: [String: String] = [
        "com.google.Chrome": "Google Chrome",
        "com.google.Chrome.beta": "Google Chrome Beta",
        "com.google.Chrome.dev": "Google Chrome Dev",
        "com.google.Chrome.canary": "Google Chrome Canary",
        "org.chromium.Chromium": "Chromium",
        "com.brave.Browser": "Brave",
    ]

    /// Chromium browsers end a window title with "- Google Chrome – Profile"
    /// when more than one profile exists. Returns that profile name, if any.
    public static func browserProfile(bundleID: String, title: String) -> String? {
        guard let name = chromiumNames[bundleID],
              let range = title.range(of: name, options: .backwards) else { return nil }
        let separators = CharacterSet.whitespaces.union(CharacterSet(charactersIn: "–—-"))
        let rest = title[range.upperBound...].trimmingCharacters(in: separators)
        return rest.isEmpty ? nil : rest
    }

    // MARK: Geometry

    /// The display a frame belongs to: the one holding its centre, else the
    /// one it overlaps most, else the first.
    public static func display(for frame: Rect, in displays: [DisplayFrame]) -> DisplayFrame? {
        if let hit = displays.first(where: { $0.frame.contains(px: frame.midX, py: frame.midY) }) {
            return hit
        }
        let best = displays.max { $0.frame.intersectionArea(frame) < $1.frame.intersectionArea(frame) }
        if let best, best.frame.intersectionArea(frame) > 0 { return best }
        return displays.first
    }

    public static func saved(windowID: UInt32, bundleID: String, profile: String?,
                             frame: Rect, displays: [DisplayFrame]) -> SavedWindow? {
        guard let d = display(for: frame, in: displays) else { return nil }
        let rel = Rect(x: frame.x - d.frame.x, y: frame.y - d.frame.y, w: frame.w, h: frame.h)
        return SavedWindow(windowID: windowID, bundleID: bundleID, profile: profile,
                           displayUUID: d.uuid, rel: rel,
                           displayW: d.frame.w, displayH: d.frame.h)
    }

    /// Global frame a saved position maps to on the displays as they are now.
    /// Scales proportionally if the display's resolution differs from when saved.
    /// Returns nil if that display is not connected.
    public static func target(rel: Rect, displayUUID: String, displayW: Double, displayH: Double,
                              displays: [DisplayFrame]) -> Rect? {
        guard let d = displays.first(where: { $0.uuid == displayUUID }) else { return nil }
        let sameSize = abs(d.frame.w - displayW) < 1 && abs(d.frame.h - displayH) < 1
        if sameSize || displayW <= 0 || displayH <= 0 {
            return Rect(x: d.frame.x + rel.x, y: d.frame.y + rel.y, w: rel.w, h: rel.h)
        }
        let sx = d.frame.w / displayW
        let sy = d.frame.h / displayH
        return Rect(x: (d.frame.x + rel.x * sx).rounded(), y: (d.frame.y + rel.y * sy).rounded(),
                    w: (rel.w * sx).rounded(), h: (rel.h * sy).rounded())
    }

    /// Where a window that this setup has never seen should go, based on where
    /// it sat on the setup the Mac just came from: the same physical display,
    /// in the same relative place, kept fully on that display. Nil if the
    /// window was not known there or its display is no longer connected.
    public static func carriedTarget(windowID: UInt32, bundleID: String, from origin: Setup?,
                                     displays: [DisplayFrame]) -> Rect? {
        guard let origin,
              let saved = origin.windows.first(where: { $0.windowID == windowID && $0.bundleID == bundleID }),
              let d = displays.first(where: { $0.uuid == saved.displayUUID }),
              var r = target(rel: saved.rel, displayUUID: saved.displayUUID,
                             displayW: saved.displayW, displayH: saved.displayH, displays: displays)
        else { return nil }
        r.w = min(r.w, d.frame.w)
        r.h = min(r.h, d.frame.h)
        r.x = min(max(r.x, d.frame.x), d.frame.x + d.frame.w - r.w)
        r.y = min(max(r.y, d.frame.y), d.frame.y + d.frame.h - r.h)
        return r
    }

    /// Slivers this thin (points) are ignored, so a window a hair over an
    /// edge is not treated as misplaced.
    static let slack = 4.0

    private static func widthOn(_ d: DisplayFrame, _ r: Rect) -> Double {
        max(0, min(r.x + r.w, d.frame.x + d.frame.w) - max(r.x, d.frame.x))
    }

    private static func heightOn(_ d: DisplayFrame, _ r: Rect) -> Double {
        max(0, min(r.y + r.h, d.frame.y + d.frame.h) - max(r.y, d.frame.y))
    }

    /// True when a window shows on more than one display at once.
    public static func straddles(_ r: Rect, displays: [DisplayFrame]) -> Bool {
        displays.filter { widthOn($0, r) > slack && heightOn($0, r) > slack }.count > 1
    }

    /// Where a window should be so that all of it can be seen. One across two
    /// displays fills the display holding most of its width; one hanging off
    /// the outer edge of a display is slid back on, and shrunk only if it is
    /// bigger than the display. A window already fully visible is unchanged.
    public static func onScreen(_ r: Rect, displays: [DisplayFrame]) -> Rect {
        if straddles(r, displays: displays) { return ontoOneDisplay(r, displays: displays) }
        func distance(_ d: DisplayFrame) -> Double {
            let dx = (r.x + r.w / 2) - (d.frame.x + d.frame.w / 2)
            let dy = (r.y + r.h / 2) - (d.frame.y + d.frame.h / 2)
            return dx * dx + dy * dy
        }
        let showing = displays.filter { $0.frame.intersectionArea(r) > 0 }
        guard let d = showing.max(by: { $0.frame.intersectionArea(r) < $1.frame.intersectionArea(r) })
                ?? displays.min(by: { distance($0) < distance($1) }) else { return r }
        let f = d.frame
        let inside = r.x >= f.x - slack && r.y >= f.y - slack
            && r.x + r.w <= f.x + f.w + slack && r.y + r.h <= f.y + f.h + slack
        if inside { return r }
        var out = r
        out.w = min(r.w, f.w)
        out.h = min(r.h, f.h)
        out.x = min(max(r.x, f.x), f.x + f.w - out.w)
        out.y = min(max(r.y, f.y), f.y + f.h - out.h)
        return out
    }

    /// The display a window belongs to: the one holding most of its width.
    /// Area only settles a tie (e.g. displays stacked vertically).
    public static func homeDisplay(for r: Rect, in displays: [DisplayFrame]) -> DisplayFrame? {
        displays.filter { $0.frame.intersectionArea(r) > 0 }.max(by: {
            let (a, b) = (widthOn($0, r), widthOn($1, r))
            return a != b ? a < b : $0.frame.intersectionArea(r) < $1.frame.intersectionArea(r)
        })
    }

    /// The frame of a window maximised (not full screen) on a display: below
    /// the menu bar and clear of the Dock.
    public static func filling(_ d: DisplayFrame) -> Rect { d.usable ?? d.frame }

    /// A window across two displays is made to fill the display holding most
    /// of its width. Windows on a single display are returned unchanged.
    public static func ontoOneDisplay(_ r: Rect, displays: [DisplayFrame]) -> Rect {
        guard straddles(r, displays: displays), let d = homeDisplay(for: r, in: displays) else { return r }
        return filling(d)
    }

    // MARK: App spots

    /// Remembers a closed window's place so a later window of the same app
    /// (and browser profile) can take it. Most recent first, capped per app.
    public static func retire(_ w: SavedWindow, into spots: inout [AppSpot], now: Date) {
        let spot = AppSpot(bundleID: w.bundleID, profile: w.profile, displayUUID: w.displayUUID,
                           rel: w.rel, displayW: w.displayW, displayH: w.displayH, lastSeen: now)
        spots.removeAll {
            $0.bundleID == spot.bundleID && $0.profile == spot.profile
                && $0.displayUUID == spot.displayUUID && $0.rel == spot.rel
        }
        spots.insert(spot, at: 0)
        var count = 0
        spots = spots.filter { s in
            guard s.bundleID == w.bundleID && s.profile == w.profile else { return true }
            count += 1
            return count <= spotsPerApp
        }
        if spots.count > maxSpots { spots.removeLast(spots.count - maxSpots) }
    }

    /// Picks the most recent unused spot for this app and profile.
    public static func takeSpot(bundleID: String, profile: String?, spots: [AppSpot],
                                used: inout Set<Int>) -> AppSpot? {
        for (i, s) in spots.enumerated()
        where !used.contains(i) && s.bundleID == bundleID && s.profile == profile {
            used.insert(i)
            return s
        }
        return nil
    }

    // MARK: Capture

    /// Folds the current state of the screen into a setup.
    ///
    /// - `visible`: windows Accessibility can see (current desktop).
    /// - `server`: every window the window server knows, any desktop.
    /// - `frozen`: windows still waiting to be restored; their saved place is
    ///   kept untouched so a scrambled position is never recorded.
    ///
    /// Windows that no longer exist are turned into app spots.
    public static func merge(setup: inout Setup, visible: [LiveWindow],
                             server: [UInt32: ServerWindow], frozen: Set<UInt32>,
                             displays: [DisplayFrame], now: Date) {
        var out: [SavedWindow] = []
        var seen = Set<UInt32>()

        for w in visible where !frozen.contains(w.windowID) && !seen.contains(w.windowID) {
            if let s = saved(windowID: w.windowID, bundleID: w.bundleID, profile: w.profile,
                             frame: w.frame, displays: displays) {
                out.append(s)
                seen.insert(w.windowID)
            }
        }

        for old in setup.windows where !seen.contains(old.windowID) {
            // Window IDs are reused after a restart, so the app must match too.
            guard let live = server[old.windowID], live.bundleID == old.bundleID else {
                retire(old, into: &setup.spots, now: now)
                continue
            }
            if frozen.contains(old.windowID) {
                out.append(old)
            } else if let s = saved(windowID: old.windowID, bundleID: old.bundleID,
                                    profile: old.profile, frame: live.frame, displays: displays) {
                // On another desktop: position still known from the window server.
                out.append(s)
            } else {
                out.append(old)
            }
            seen.insert(old.windowID)
        }

        setup.windows = out
    }

    /// Moves saved windows that no longer exist into app spots. Run at the
    /// start of a restore, before anything is moved.
    public static func retireDead(setup: inout Setup, server: [UInt32: ServerWindow], now: Date) {
        var kept: [SavedWindow] = []
        for w in setup.windows {
            if let live = server[w.windowID], live.bundleID == w.bundleID {
                kept.append(w)
            } else {
                retire(w, into: &setup.spots, now: now)
            }
        }
        setup.windows = kept
    }
}
