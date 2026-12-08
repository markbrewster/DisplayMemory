import XCTest
@testable import DisplayMemoryCore

final class LayoutTests: XCTestCase {
    let laptop = DisplayFrame(uuid: "LAPTOP", frame: Rect(x: 0, y: 0, w: 1710, h: 1107))
    let dell = DisplayFrame(uuid: "DELL", frame: Rect(x: -2560, y: 0, w: 2560, h: 1440))
    let now = Date(timeIntervalSince1970: 1_800_000_000)

    func testSetupKeyIgnoresOrder() {
        XCTAssertEqual(Layout.setupKey(["B", "A"]), Layout.setupKey(["A", "B"]))
        XCTAssertNotEqual(Layout.setupKey(["A"]), Layout.setupKey(["A", "B"]))
    }

    func testChromeProfileFromTitle() {
        let id = "com.google.Chrome"
        XCTAssertEqual(Layout.browserProfile(bundleID: id, title: "Inbox - Google Chrome – Work"), "Work")
        XCTAssertEqual(Layout.browserProfile(bundleID: id, title: "Google Chrome – Personal"), "Personal")
        XCTAssertNil(Layout.browserProfile(bundleID: id, title: "Inbox - Google Chrome"))
        XCTAssertEqual(
            Layout.browserProfile(bundleID: id, title: "Why Google Chrome is fast - Google Chrome – Work"),
            "Work")
        XCTAssertNil(Layout.browserProfile(bundleID: "com.apple.Safari", title: "Inbox - Google Chrome – Work"))
    }

    func testDisplayForFrameUsesCentre() {
        let onDell = Rect(x: -2000, y: 100, w: 800, h: 600)
        XCTAssertEqual(Layout.display(for: onDell, in: [laptop, dell])?.uuid, "DELL")
        let straddling = Rect(x: -300, y: 100, w: 1000, h: 600) // centre at x=200
        XCTAssertEqual(Layout.display(for: straddling, in: [laptop, dell])?.uuid, "LAPTOP")
        let offscreen = Rect(x: 9000, y: 9000, w: 10, h: 10)
        XCTAssertEqual(Layout.display(for: offscreen, in: [laptop, dell])?.uuid, "LAPTOP")
    }

    func testSaveAndTargetRoundTrip() throws {
        let frame = Rect(x: -2540, y: 0, w: 2466, h: 1408)
        let s = try XCTUnwrap(Layout.saved(windowID: 1, bundleID: "a", profile: nil,
                                           frame: frame, displays: [laptop, dell]))
        XCTAssertEqual(s.displayUUID, "DELL")
        XCTAssertEqual(s.rel, Rect(x: 20, y: 0, w: 2466, h: 1408))
        let t = Layout.target(rel: s.rel, displayUUID: s.displayUUID, displayW: s.displayW,
                              displayH: s.displayH, displays: [laptop, dell])
        XCTAssertEqual(t, frame)
    }

    func testTargetFollowsDisplayThatMoved() {
        let movedDell = DisplayFrame(uuid: "DELL", frame: Rect(x: 1710, y: 0, w: 2560, h: 1440))
        let t = Layout.target(rel: Rect(x: 20, y: 0, w: 800, h: 600), displayUUID: "DELL",
                              displayW: 2560, displayH: 1440, displays: [laptop, movedDell])
        XCTAssertEqual(t, Rect(x: 1730, y: 0, w: 800, h: 600))
    }

    func testTargetScalesWhenResolutionDiffers() {
        let smallDell = DisplayFrame(uuid: "DELL", frame: Rect(x: 0, y: 0, w: 1280, h: 720))
        let t = Layout.target(rel: Rect(x: 1280, y: 720, w: 1280, h: 720), displayUUID: "DELL",
                              displayW: 2560, displayH: 1440, displays: [smallDell])
        XCTAssertEqual(t, Rect(x: 640, y: 360, w: 640, h: 360))
    }

    func testTargetNilWhenDisplayMissing() {
        XCTAssertNil(Layout.target(rel: Rect(x: 0, y: 0, w: 1, h: 1), displayUUID: "DELL",
                                   displayW: 2560, displayH: 1440, displays: [laptop]))
    }

    private func window(_ id: UInt32, _ bundle: String, profile: String? = nil, x: Double) -> SavedWindow {
        SavedWindow(windowID: id, bundleID: bundle, profile: profile, displayUUID: "DELL",
                    rel: Rect(x: x, y: 0, w: 800, h: 600), displayW: 2560, displayH: 1440)
    }

    func testSpotsArePerProfileAndMostRecentFirst() {
        var spots: [AppSpot] = []
        Layout.retire(window(1, "chrome", profile: "Work", x: 10), into: &spots, now: now)
        Layout.retire(window(2, "chrome", profile: "Home", x: 20), into: &spots, now: now)
        Layout.retire(window(3, "chrome", profile: "Work", x: 30), into: &spots, now: now)

        var used = Set<Int>()
        XCTAssertEqual(Layout.takeSpot(bundleID: "chrome", profile: "Work", spots: spots, used: &used)?.rel.x, 30)
        XCTAssertEqual(Layout.takeSpot(bundleID: "chrome", profile: "Work", spots: spots, used: &used)?.rel.x, 10)
        XCTAssertNil(Layout.takeSpot(bundleID: "chrome", profile: "Work", spots: spots, used: &used))
        XCTAssertEqual(Layout.takeSpot(bundleID: "chrome", profile: "Home", spots: spots, used: &used)?.rel.x, 20)
        XCTAssertNil(Layout.takeSpot(bundleID: "chrome", profile: nil, spots: spots, used: &used))
    }

    func testSpotsAreCappedPerApp() {
        var spots: [AppSpot] = []
        for i in 0..<10 {
            Layout.retire(window(UInt32(i), "a", x: Double(i)), into: &spots, now: now)
        }
        Layout.retire(window(99, "b", x: 99), into: &spots, now: now)
        XCTAssertEqual(spots.filter { $0.bundleID == "a" }.count, Layout.spotsPerApp)
        XCTAssertEqual(spots.filter { $0.bundleID == "b" }.count, 1)
    }

    func testMergeDropsClosedWindowsIntoSpots() {
        var setup = Setup(key: "k", displays: [], windows: [window(1, "a", x: 10), window(2, "b", x: 20)],
                          lastSeen: now)
        // Window 2 has closed; window 1 moved.
        let visible = [LiveWindow(windowID: 1, bundleID: "a", profile: nil,
                                  frame: Rect(x: -2000, y: 50, w: 900, h: 700))]
        let server: [UInt32: ServerWindow] = [1: ServerWindow(bundleID: "a", frame: visible[0].frame)]
        Layout.merge(setup: &setup, visible: visible, server: server, frozen: [],
                     displays: [laptop, dell], now: now)
        XCTAssertEqual(setup.windows.map(\.windowID), [1])
        XCTAssertEqual(setup.windows[0].rel, Rect(x: 560, y: 50, w: 900, h: 700))
        XCTAssertEqual(setup.spots.map(\.bundleID), ["b"])
    }

    func testMergeNeverRecordsFrozenWindows() {
        let original = window(1, "a", x: 10)
        var setup = Setup(key: "k", displays: [], windows: [original], lastSeen: now)
        // macOS threw the window onto the laptop; it is still waiting to be restored.
        let scrambled = Rect(x: 100, y: 100, w: 400, h: 300)
        Layout.merge(setup: &setup,
                     visible: [LiveWindow(windowID: 1, bundleID: "a", profile: nil, frame: scrambled)],
                     server: [1: ServerWindow(bundleID: "a", frame: scrambled)],
                     frozen: [1], displays: [laptop, dell], now: now)
        XCTAssertEqual(setup.windows, [original])
    }

    func testMergeTracksOtherDesktopFromWindowServer() {
        var setup = Setup(key: "k", displays: [], windows: [window(1, "a", profile: "Work", x: 10)],
                          lastSeen: now)
        let moved = Rect(x: 200, y: 100, w: 500, h: 400)
        Layout.merge(setup: &setup, visible: [], server: [1: ServerWindow(bundleID: "a", frame: moved)],
                     frozen: [], displays: [laptop, dell], now: now)
        XCTAssertEqual(setup.windows.count, 1)
        XCTAssertEqual(setup.windows[0].displayUUID, "LAPTOP")
        XCTAssertEqual(setup.windows[0].profile, "Work")
    }

    func testReusedWindowIDFromAnotherAppIsNotRecognised() {
        var setup = Setup(key: "k", displays: [], windows: [window(1, "a", x: 10)], lastSeen: now)
        let server: [UInt32: ServerWindow] = [1: ServerWindow(bundleID: "other", frame: Rect(x: 0, y: 0, w: 1, h: 1))]
        Layout.retireDead(setup: &setup, server: server, now: now)
        XCTAssertTrue(setup.windows.isEmpty)
        XCTAssertEqual(setup.spots.count, 1)
    }

    func testCarriedWindowStaysOnItsDisplay() {
        // Opened full-width on the laptop alone (1920 wide), then docked (1710 wide).
        let alone = DisplayFrame(uuid: "LAPTOP", frame: Rect(x: 0, y: 0, w: 1920, h: 1243))
        let w = Layout.saved(windowID: 7, bundleID: "com.google.Chrome", profile: "Work",
                             frame: Rect(x: 0, y: 38, w: 1920, h: 1144), displays: [alone])!
        let origin = Setup(key: "LAPTOP", displays: [], windows: [w], configs: [], lastSeen: now)
        let t = Layout.carriedTarget(windowID: 7, bundleID: "com.google.Chrome", from: origin,
                                     displays: [laptop, dell])!
        XCTAssertEqual(Layout.display(for: t, in: [laptop, dell])?.uuid, "LAPTOP")
        XCTAssertGreaterThanOrEqual(t.x, 0)
        XCTAssertLessThanOrEqual(t.x + t.w, 1710)
        XCTAssertLessThanOrEqual(t.y + t.h, 1107)
        // Unknown window, wrong app, or a display that has gone: no opinion.
        XCTAssertNil(Layout.carriedTarget(windowID: 8, bundleID: "com.google.Chrome", from: origin, displays: [laptop, dell]))
        XCTAssertNil(Layout.carriedTarget(windowID: 7, bundleID: "com.apple.finder", from: origin, displays: [laptop, dell]))
        XCTAssertNil(Layout.carriedTarget(windowID: 7, bundleID: "com.google.Chrome", from: origin, displays: [dell]))
        XCTAssertNil(Layout.carriedTarget(windowID: 7, bundleID: "com.google.Chrome", from: nil, displays: [laptop]))
    }

    func testStraddlingWindowFillsTheDisplayHoldingMostOfItsWidth() {
        let all = [laptop, dell]
        // 2360 wide, starting 1067 left of the laptop: 1293 of it is on the laptop.
        let half = Rect(x: -1067, y: 78, w: 2360, h: 1012)
        XCTAssertTrue(Layout.straddles(half, displays: all))
        XCTAssertEqual(Layout.ontoOneDisplay(half, displays: all), laptop.frame)
        // Small window, mostly on the Dell: fills the Dell.
        XCTAssertEqual(Layout.ontoOneDisplay(Rect(x: -900, y: 100, w: 1000, h: 600), displays: all), dell.frame)
        // Hangs below the laptop so the Dell shows more area, but width decides.
        XCTAssertEqual(Layout.ontoOneDisplay(Rect(x: -500, y: 900, w: 1200, h: 500), displays: all), laptop.frame)
        // Already on one display: untouched.
        let fine = Rect(x: 100, y: 100, w: 800, h: 600)
        XCTAssertEqual(Layout.ontoOneDisplay(fine, displays: all), fine)
        // Fills the usable area (below the menu bar, clear of the Dock) when known.
        let usable = Rect(x: 0, y: 34, w: 1710, h: 1000)
        let withBars = DisplayFrame(uuid: "LAPTOP", frame: laptop.frame, usable: usable)
        XCTAssertEqual(Layout.ontoOneDisplay(half, displays: [withBars, dell]), usable)
    }

    func testWindowHangingOffAnEdgeIsPulledOnScreen() {
        let all = [laptop, dell]
        // 1920 wide on the 1710-wide laptop, nothing to its right: shrunk to fit.
        XCTAssertEqual(Layout.onScreen(Rect(x: 0, y: 34, w: 1920, h: 1012), displays: all),
                       Rect(x: 0, y: 34, w: 1710, h: 1012))
        // Fits, but hangs off the right and bottom: slid back, size kept.
        XCTAssertEqual(Layout.onScreen(Rect(x: 1200, y: 800, w: 800, h: 600), displays: all),
                       Rect(x: 910, y: 507, w: 800, h: 600))
        // Off the far left of the Dell.
        XCTAssertEqual(Layout.onScreen(Rect(x: -2800, y: 100, w: 800, h: 600), displays: all),
                       Rect(x: -2560, y: 100, w: 800, h: 600))
        // Wholly off every display: brought onto the nearest one.
        XCTAssertEqual(Layout.onScreen(Rect(x: 5000, y: 100, w: 800, h: 600), displays: all),
                       Rect(x: 910, y: 100, w: 800, h: 600))
        // A hair over an edge, or a sliver on the next display, is left alone.
        let hair = Rect(x: 20, y: 34, w: 1693, h: 962)
        XCTAssertEqual(Layout.onScreen(hair, displays: all), hair)
        let sliver = Rect(x: -3, y: 34, w: 1000, h: 600)
        XCTAssertEqual(Layout.onScreen(sliver, displays: all), sliver)
        // Across two displays still fills one.
        XCTAssertEqual(Layout.onScreen(Rect(x: -900, y: 100, w: 1000, h: 600), displays: all), dell.frame)
    }

    func testHomeDisplayAndFilling() {
        let dellBars = DisplayFrame(uuid: "DELL", frame: dell.frame, usable: Rect(x: -2560, y: 0, w: 2560, h: 1440))
        // Wholly on the Dell after a drag from the laptop.
        let r = Rect(x: -2300, y: 200, w: 1710, h: 1012)
        XCTAssertEqual(Layout.homeDisplay(for: r, in: [laptop, dellBars])?.uuid, "DELL")
        XCTAssertEqual(Layout.filling(dellBars), Rect(x: -2560, y: 0, w: 2560, h: 1440))
        XCTAssertEqual(Layout.filling(laptop), laptop.frame)
        XCTAssertNil(Layout.homeDisplay(for: Rect(x: 9000, y: 0, w: 10, h: 10), in: [laptop, dell]))
    }
}
