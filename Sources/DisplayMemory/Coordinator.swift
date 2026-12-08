import AppKit
import DisplayMemoryCore

/// The state machine that decides when to record window positions and when to
/// put them back.
///
/// - tracking:  the setup is stable; positions are recorded every few seconds.
/// - frozen:    displays are changing (or the Mac is asleep). Nothing is
///              recorded, so the scramble macOS causes can never be saved.
/// - restoring: resolution, arrangement and windows are being put back.
///
/// Windows on another desktop cannot be moved until that desktop is showing,
/// so they stay "pending" (and are not recorded) until you switch to it.
final class Coordinator {
    enum Phase: String { case tracking, frozen, restoring }

    private let store: Store
    private let scanner = WindowScanner()

    private(set) var phase: Phase = .tracking
    private(set) var currentKey = ""
    private(set) var lastEvent = "Started"
    var onChange: (() -> Void)?

    // Transition
    private var keyBeforeChange = ""
    private var displaySetChanged = false
    private var wakePending = false
    private var settleTimer: Timer?
    private var ignoreDisplayEventsUntil = Date.distantPast

    // Tracking
    private var captureTimer: Timer?
    private var previousSetup: Setup?
    private var lastChange = Date.distantPast
    /// Windows currently across two displays: the frame last seen, how many
    /// scans it has sat still, and how often it has been asked to move.
    private var mouseMonitor: Any?
    /// The display each window was last settled on, and when it was first
    /// seen, so a window you move to another display can be made to fill it.
    private var home: [UInt32: (uuid: String, since: Date)] = [:]
    private var lastMouseCheck = Date.distantPast
    private var straddling: [UInt32: (frame: Rect, still: Int, tries: Int)] = [:]

    // Current restore
    private var restoreSource: Setup?
    /// The setup the Mac was on before this restore, for windows opened there.
    private var originSetup: Setup?
    private var epochIDs = Set<UInt32>()
    private var handled = Set<UInt32>()
    private var attempts: [UInt32: Int] = [:]
    private var assignedSpots: [UInt32: AppSpot] = [:]
    private var usedSpots = Set<Int>()
    private var undoFrames: [UInt32: Rect] = [:]
    private var lastTargets: [UInt32: Rect] = [:]
    private var epochStart = Date.distantPast
    private var scheduled: [DispatchWorkItem] = []

    private static let settleDelay: TimeInterval = 2.0
    private static let passDelays: [TimeInterval] = [0, 1.0, 2.5, 5.0]
    private static let maxAttempts = 4
    private static let newWindowGrace: TimeInterval = 15 * 60

    init(store: Store) {
        self.store = store
    }

    var paused: Bool { store.data.paused }
    /// Remembered windows that exist but have not been put back yet, because
    /// they are on a desktop that has not been shown since the restore.
    var pendingCount: Int {
        guard let setup = store.data.setups[currentKey] else { return 0 }
        return setup.windows.filter { epochIDs.contains($0.windowID) && !handled.contains($0.windowID) }.count
    }

    /// New windows are only given their app's last spot for a while after a
    /// restore; after that an unplaced window is assumed to be where you want it.
    private var acceptingNewWindows: Bool {
        Date().timeIntervalSince(epochStart) < Coordinator.newWindowGrace
    }
    var trackedCount: Int { store.data.setups[currentKey]?.windows.count ?? 0 }
    var currentSetup: Setup? { store.data.setups[currentKey] }
    var canUndo: Bool { !undoFrames.isEmpty }
    var canReapply: Bool { restoreSource?.key == currentKey && phase == .tracking }

    // MARK: Lifecycle

    func start() {
        let displays = DisplayManager.displays()
        currentKey = DisplayManager.key(for: displays)
        ensureSetup(displays)
        Log.write("started on '\(currentSetup?.title ?? "?")', \(store.data.setups.count) setup(s) known")

        CGDisplayRegisterReconfigurationCallback({ _, flags, userInfo in
            guard let userInfo else { return }
            Unmanaged<Coordinator>.fromOpaque(userInfo).takeUnretainedValue().displayReconfigured(flags)
        }, Unmanaged.passUnretained(self).toOpaque())

        let center = NSWorkspace.shared.notificationCenter
        center.addObserver(self, selector: #selector(willSleep), name: NSWorkspace.willSleepNotification, object: nil)
        center.addObserver(self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(didWake), name: NSWorkspace.screensDidWakeNotification, object: nil)
        center.addObserver(self, selector: #selector(spaceChanged), name: NSWorkspace.activeSpaceDidChangeNotification, object: nil)

        // Letting go of a window is when it may have been left across two
        // displays or off an edge, so check right then instead of on the next scan.
        mouseMonitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseUp) { [weak self] _ in
            self?.mouseReleased()
        }

        captureTimer = Timer.scheduledTimer(withTimeInterval: 2.0, repeats: true) { [weak self] _ in
            self?.captureTick()
        }
    }

    func shutdown() {
        store.saveNow()
    }

    private func ensureSetup(_ displays: [LiveDisplay]) {
        guard store.data.setups[currentKey] == nil, !displays.isEmpty else { return }
        store.data.setups[currentKey] = Setup(key: currentKey, displays: displays.map(\.info),
                                              configs: DisplayManager.currentConfigs(displays),
                                              lastSeen: Date())
        store.saveSoon()
    }

    private func event(_ text: String) {
        lastEvent = text
        Log.write(text)
        onChange?()
    }

    // MARK: Tracking

    private func captureTick() {
        guard phase == .tracking, !paused, WindowScanner.isTrusted else { return }
        let displays = DisplayManager.displays()
        guard !displays.isEmpty else { return }
        if DisplayManager.key(for: displays) != currentKey {
            // A display change arrived without a callback; treat it as one.
            beginTransition()
            displaySetChanged = true
            scheduleSettle()
            return
        }
        guard var setup = store.data.setups[currentKey] else { ensureSetup(displays); return }
        let before = setup
        let visible = scanner.visibleWindows(excluding: Set(store.data.excludedApps))
        tidyStraddlers(visible, frames: displays.map(\.frame))
        Layout.merge(setup: &setup, visible: visible.map(\.live), server: scanner.serverWindows(),
                     frozen: epochIDs.subtracting(handled), displays: displays.map(\.frame), now: Date())
        setup.displays = displays.map(\.info)
        setup.configs = DisplayManager.currentConfigs(displays)
        if setup != before {
            setup.lastSeen = Date()
            previousSetup = before
            lastChange = Date()
            store.data.setups[currentKey] = setup
            store.saveSoon()
        }
    }

    /// Makes a window that sits across two displays, or hangs off the edge of
    /// one, fully visible. Waits until the window has been still for two scans
    /// with no mouse button down, so it never fights a drag in progress, and
    /// gives up after two tries on a window that will not move.
    /// Some apps (Chrome among them) apply only part of a move the first
    /// time. Checks shortly afterwards and asks again if the window is not
    /// where it was sent, unless you have picked it up again.
    private func confirm(_ window: AXWindow, at target: Rect) {
        for delay in [0.25, 0.7, 1.4] {
            DispatchQueue.main.asyncAfter(deadline: .now() + delay) { [weak self] in
                guard let self, self.phase == .tracking, NSEvent.pressedMouseButtons == 0,
                      let now = self.scanner.currentFrame(window.element), !now.isClose(to: target) else { return }
                self.scanner.setFrame(window.element, to: target)
                Log.write("  asked again: \(window.bundleID) #\(window.id) was \(self.describe(now))")
            }
        }
    }

    private func mouseReleased() {
        guard phase == .tracking, !paused, Date().timeIntervalSince(lastMouseCheck) > 0.3 else { return }
        lastMouseCheck = Date()
        // Short wait so any snap animation has finished.
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in
            guard let self, self.phase == .tracking, !self.paused, WindowScanner.isTrusted,
                  NSEvent.pressedMouseButtons == 0 else { return }
            let frames = DisplayManager.displays().map(\.frame)
            // Cheap check first: most clicks leave nothing out of place.
            guard self.scanner.serverWindows().contains(where: { id, window in
                if Layout.onScreen(window.frame, displays: frames) != window.frame { return true }
                guard let known = self.home[id] else { return false }
                return Layout.homeDisplay(for: window.frame, in: frames)?.uuid != known.uuid
            }) else { return }
            self.tidyStraddlers(self.scanner.visibleWindows(excluding: Set(self.store.data.excludedApps)),
                                frames: frames, immediate: true)
        }
    }

    private func tidyStraddlers(_ visible: [AXWindow], frames: [DisplayFrame], immediate: Bool = false) {
        let mouseUp = NSEvent.pressedMouseButtons == 0
        let now = Date()
        var next: [UInt32: (frame: Rect, still: Int, tries: Int)] = [:]
        for window in visible {
            // Moved to a different display since it last settled: fill that display.
            if mouseUp, let display = Layout.homeDisplay(for: window.frame, in: frames) {
                let known = home[window.id]
                home[window.id] = (display.uuid, known?.since ?? now)
                // Not for a window that has only just appeared; apps often
                // open a window in one place and then put it where it belongs.
                if let known, known.uuid != display.uuid, now.timeIntervalSince(known.since) > 3 {
                    let target = Layout.filling(display)
                    if !window.frame.isClose(to: target) {
                        scanner.setFrame(window.element, to: target)
                        confirm(window, at: target)
                        Log.write("moved to another display, filled it: \(window.bundleID) #\(window.id) \(describe(window.frame)) -> \(describe(target))")
                    }
                    continue
                }
            }
            let target = Layout.onScreen(window.frame, displays: frames)
            guard target != window.frame else { continue }
            var entry = straddling[window.id] ?? (frame: window.frame, still: 0, tries: 0)
            entry.still = entry.frame == window.frame ? entry.still + 1 : 1
            entry.frame = window.frame
            if immediate || entry.still >= 2, entry.tries < 2, mouseUp {
                scanner.setFrame(window.element, to: target)
                confirm(window, at: target)
                entry.tries += 1
                entry.still = 0
                Log.write("made \(window.bundleID) #\(window.id) fully visible: \(describe(window.frame)) -> \(describe(target))")
            }
            next[window.id] = entry
        }
        straddling = next
        if home.count > 1000 { home = [:] }
    }

    /// Stops recording. If the layout changed moments ago, that change may be
    /// macOS already moving windows for the display change, so it is undone.
    private func freeze() {
        if Date().timeIntervalSince(lastChange) < 1.5, let previous = previousSetup, previous.key == currentKey {
            store.data.setups[currentKey] = previous
            Log.write("undid a layout change recorded within 1.5s of the display change")
        }
        previousSetup = nil
        lastChange = .distantPast
        store.saveNow()
    }

    // MARK: Display changes

    private func displayReconfigured(_ flags: CGDisplayChangeSummaryFlags) {
        guard Date() >= ignoreDisplayEventsUntil else { return }
        beginTransition()
        if !flags.contains(.beginConfigurationFlag),
           !flags.isDisjoint(with: [.addFlag, .removeFlag, .enabledFlag, .disabledFlag, .mirrorFlag, .unMirrorFlag]) {
            displaySetChanged = true
        }
        scheduleSettle()
    }

    private func beginTransition() {
        switch phase {
        case .tracking:
            freeze()
            keyBeforeChange = currentKey
            displaySetChanged = false
            phase = .frozen
            event("Displays changing - layout frozen")
        case .restoring:
            // Displays changed again mid-restore: stop and start over once settled.
            cancelScheduled()
            displaySetChanged = true
            phase = .frozen
        case .frozen:
            break
        }
    }

    private func scheduleSettle(after delay: TimeInterval = Coordinator.settleDelay) {
        settleTimer?.invalidate()
        settleTimer = Timer.scheduledTimer(withTimeInterval: delay, repeats: false) { [weak self] _ in
            self?.settle()
        }
    }

    /// Runs once display events have gone quiet.
    private func settle() {
        guard phase == .frozen else { return }
        let displays = DisplayManager.displays()
        guard !displays.isEmpty else { scheduleSettle(); return }
        let newKey = DisplayManager.key(for: displays)
        let needsRestore = newKey != keyBeforeChange || displaySetChanged || wakePending
        wakePending = false
        displaySetChanged = false

        if paused {
            currentKey = newKey
            ensureSetup(displays)
            resetEpoch()
            phase = .tracking
            event("Paused - nothing restored")
        } else if needsRestore {
            beginRestore(key: newKey, displays: displays, applyDisplayConfig: true)
        } else {
            // Same displays, only a setting changed (e.g. you picked a new
            // resolution). That was your choice, so adopt it.
            phase = .tracking
            event("Display settings changed - keeping your change")
        }
    }

    @objc private func willSleep() {
        if phase == .tracking {
            freeze()
            keyBeforeChange = currentKey
            displaySetChanged = false
            phase = .frozen
            Log.write("sleeping - layout frozen")
        }
        wakePending = true
        settleTimer?.invalidate()
    }

    @objc private func didWake() {
        guard phase == .frozen else { return }
        scheduleSettle(after: 3.0)
    }

    // MARK: Restore

    private func beginRestore(key: String, displays: [LiveDisplay], applyDisplayConfig: Bool) {
        phase = .restoring
        currentKey = key
        cancelScheduled()
        guard let setup = store.data.setups[key] else {
            ensureSetup(displays)
            resetEpoch()
            phase = .tracking
            event("New setup '\(currentSetup?.title ?? "?")' - learning it")
            return
        }
        restoreSource = setup
        originSetup = keyBeforeChange != key ? store.data.setups[keyBeforeChange] : nil
        var delay: TimeInterval = 0
        if applyDisplayConfig {
            // Our own change produces display events; ignore them while it lands.
            ignoreDisplayEventsUntil = Date().addingTimeInterval(4)
            if DisplayManager.apply(setup.configs, to: displays) {
                delay = 2.0
            } else {
                ignoreDisplayEventsUntil = .distantPast
            }
        }
        schedule(after: delay) { [weak self] in self?.startEpoch() }
        event("Restoring '\(setup.title)'")
    }

    private func resetEpoch() {
        epochIDs = []
        handled = []
        attempts = [:]
        assignedSpots = [:]
        usedSpots = []
        undoFrames = [:]
        lastTargets = [:]
        epochStart = .distantPast
        home = [:]
    }

    private func startEpoch() {
        guard phase == .restoring, var setup = store.data.setups[currentKey] else { return }
        let server = scanner.serverWindows()
        resetEpoch()
        epochIDs = Set(server.keys)
        epochStart = Date()
        let before = setup.windows.count
        Layout.retireDead(setup: &setup, server: server, now: Date())
        store.data.setups[currentKey] = setup
        Log.write("restore: \(before) saved, \(setup.windows.count) still open, \(setup.spots.count) app spot(s)")

        for (index, delay) in Coordinator.passDelays.enumerated() {
            let isLast = index == Coordinator.passDelays.count - 1
            schedule(after: delay) { [weak self] in
                guard let self, self.phase == .restoring else { return }
                self.runPass()
                if isLast { self.finishRestore() }
            }
        }
    }

    /// Moves every window that is visible, known to this restore and not yet
    /// in place. Safe to call repeatedly; each call also verifies the last one.
    @discardableResult
    private func runPass() -> Int {
        guard WindowScanner.isTrusted, let setup = store.data.setups[currentKey] else { return 0 }
        let frames = DisplayManager.displays().map(\.frame)
        let savedByID = Dictionary(setup.windows.map { ($0.windowID, $0) }, uniquingKeysWith: { a, _ in a })
        let visible = scanner.visibleWindows(excluding: Set(store.data.excludedApps))
            .sorted { $0.id < $1.id }
        var moved = 0

        for window in visible where epochIDs.contains(window.id) && !handled.contains(window.id) {
            let savedTarget: Rect?
            if let saved = savedByID[window.id], saved.bundleID == window.bundleID {
                savedTarget = Layout.target(rel: saved.rel, displayUUID: saved.displayUUID,
                                       displayW: saved.displayW, displayH: saved.displayH, displays: frames)
            } else {
                // Not seen on this setup before: use the app's last spot here.
                if assignedSpots[window.id] == nil, acceptingNewWindows {
                    assignedSpots[window.id] = Layout.takeSpot(bundleID: window.bundleID, profile: window.profile,
                                                               spots: setup.spots, used: &usedSpots)
                }
                let spotTarget = assignedSpots[window.id].flatMap {
                    Layout.target(rel: $0.rel, displayUUID: $0.displayUUID,
                                  displayW: $0.displayW, displayH: $0.displayH, displays: frames)
                }
                // No spot either: keep it on the display it was on before the
                // change, rather than wherever macOS dropped it.
                savedTarget = spotTarget ?? Layout.carriedTarget(windowID: window.id, bundleID: window.bundleID,
                                                            from: originSetup, displays: frames)
            }
            // Whatever was decided above, a window never ends up across two
            // displays or hanging off the edge of one. A window with no saved
            // place is only moved if it is in one of those states.
            let target = Layout.onScreen(savedTarget ?? window.frame, displays: frames)
            if window.frame.isClose(to: target) { handled.insert(window.id); continue }

            let tries = attempts[window.id, default: 0]
            if tries >= Coordinator.maxAttempts {
                handled.insert(window.id)
                Log.write("  gave up: \(window.bundleID) #\(window.id) wanted \(describe(target)) has \(describe(window.frame))")
                continue
            }
            if undoFrames[window.id] == nil { undoFrames[window.id] = window.frame }
            scanner.setFrame(window.element, to: target)
            home[window.id] = nil
            lastTargets[window.id] = target
            attempts[window.id] = tries + 1
            moved += 1
        }
        if moved > 0 { Log.write("  pass moved \(moved) window(s)") }
        return moved
    }

    /// Marks everything now visible as dealt with, noting any window that
    /// would not go where it was asked.
    private func closeVisible() {
        for window in scanner.visibleWindows(excluding: Set(store.data.excludedApps)) {
            if !handled.contains(window.id), let target = lastTargets[window.id], !window.frame.isClose(to: target) {
                Log.write("  not in place: \(window.bundleID) #\(window.id) wanted \(describe(target)) has \(describe(window.frame))")
            }
            handled.insert(window.id)
        }
    }

    private func finishRestore() {
        // Whatever is visible has had its chances; only other desktops stay pending.
        closeVisible()
        home = [:]
        phase = .tracking
        let pending = pendingCount
        event("Restored '\(currentSetup?.title ?? "?")': \(undoFrames.count) moved"
              + (pending > 0 ? ", \(pending) waiting on another desktop" : ""))
    }

    @objc private func spaceChanged() {
        guard phase == .tracking, !paused else { return }
        let unplaced = !epochIDs.subtracting(handled).isEmpty
        guard pendingCount > 0 || (acceptingNewWindows && unplaced) else { return }
        // Let the desktop switch animation finish, then place what just appeared.
        var moved = 0
        for delay in [0.4, 1.2] {
            schedule(after: delay) { [weak self] in
                guard let self, self.phase == .tracking else { return }
                moved += self.runPass()
            }
        }
        schedule(after: 2.4) { [weak self] in
            guard let self, self.phase == .tracking else { return }
            moved += self.runPass()
            self.closeVisible()
            guard moved > 0 else { return }
            self.event("Restored windows on this desktop"
                       + (self.pendingCount > 0 ? ", \(self.pendingCount) still waiting elsewhere" : ""))
        }
    }

    private func schedule(after delay: TimeInterval, _ block: @escaping () -> Void) {
        let item = DispatchWorkItem(block: block)
        scheduled.append(item)
        DispatchQueue.main.asyncAfter(deadline: .now() + delay, execute: item)
    }

    private func cancelScheduled() {
        scheduled.forEach { $0.cancel() }
        scheduled = []
    }

    private func describe(_ r: Rect) -> String {
        "(\(Int(r.x)),\(Int(r.y)) \(Int(r.w))x\(Int(r.h)))"
    }

    // MARK: Menu actions

    func setPaused(_ value: Bool) {
        store.data.paused = value
        store.saveNow()
        event(value ? "Paused" : "Resumed")
    }

    /// Puts windows back where they were before the last restore moved them.
    func undoLastRestore() {
        guard phase == .tracking, !undoFrames.isEmpty else { return }
        let visible = scanner.visibleWindows(excluding: [])
        var count = 0
        for window in visible {
            if let frame = undoFrames[window.id] {
                scanner.setFrame(window.element, to: frame)
                count += 1
            }
        }
        undoFrames = [:]
        epochIDs = []
        handled = []
        home = [:]
        event("Undid last restore (\(count) window(s))")
    }

    /// Runs the last restore again from the same saved layout.
    func reapplyLastRestore() {
        guard canReapply, let source = restoreSource else { return }
        store.data.setups[currentKey] = source
        beginRestore(key: currentKey, displays: DisplayManager.displays(), applyDisplayConfig: false)
    }

    func forget(setupKey: String) {
        store.data.setups[setupKey] = nil
        if setupKey == currentKey {
            resetEpoch()
            restoreSource = nil
            ensureSetup(DisplayManager.displays())
        }
        store.saveNow()
        event("Forgot a setup")
    }

    func setExcluded(_ bundleID: String, _ excluded: Bool) {
        var set = Set(store.data.excludedApps)
        if excluded { set.insert(bundleID) } else { set.remove(bundleID) }
        store.data.excludedApps = set.sorted()
        if excluded {
            for key in store.data.setups.keys {
                store.data.setups[key]?.windows.removeAll { $0.bundleID == bundleID }
                store.data.setups[key]?.spots.removeAll { $0.bundleID == bundleID }
            }
        }
        store.saveNow()
        onChange?()
    }

    var setups: [Setup] { store.data.setups.values.sorted { $0.lastSeen > $1.lastSeen } }
    var excludedApps: Set<String> { Set(store.data.excludedApps) }
}
