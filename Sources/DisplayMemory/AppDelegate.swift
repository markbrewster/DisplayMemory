import AppKit
import ServiceManagement
import DisplayMemoryCore

/// A menu item that runs a closure.
private final class ActionItem: NSMenuItem {
    private let handler: () -> Void

    init(_ title: String, checked: Bool = false, enabled: Bool = true, _ handler: @escaping () -> Void) {
        self.handler = handler
        super.init(title: title, action: #selector(run), keyEquivalent: "")
        target = self
        state = checked ? .on : .off
        isEnabled = enabled
    }

    @available(*, unavailable)
    required init(coder: NSCoder) { fatalError("not used") }

    @objc private func run() { handler() }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private var statusItem: NSStatusItem!
    private let store = Store()
    private lazy var coordinator = Coordinator(store: store)
    private var accessTimer: Timer?

    func applicationDidFinishLaunching(_ notification: Notification) {
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let menu = NSMenu()
        menu.delegate = self
        menu.autoenablesItems = false
        statusItem.menu = menu

        coordinator.onChange = { [weak self] in self?.updateIcon() }
        coordinator.start()
        updateIcon()

        if !WindowScanner.isTrusted {
            WindowScanner.promptForAccess()
            // Start working as soon as access is granted, without a relaunch.
            accessTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
                guard WindowScanner.isTrusted else { return }
                timer.invalidate()
                Log.write("Accessibility access granted")
                self?.updateIcon()
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        coordinator.shutdown()
    }

    private func updateIcon() {
        let name: String
        if !WindowScanner.isTrusted {
            name = "exclamationmark.triangle"
        } else if coordinator.paused {
            name = "pause.rectangle"
        } else {
            name = "macwindow.on.rectangle"
        }
        let image = NSImage(systemSymbolName: name, accessibilityDescription: "DisplayMemory")
        image?.isTemplate = true
        statusItem.button?.image = image
    }

    // MARK: Menu

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()

        if !WindowScanner.isTrusted {
            menu.addItem(info("Needs Accessibility access to move windows"))
            menu.addItem(ActionItem("Open Accessibility Settings…") {
                let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")!
                NSWorkspace.shared.open(url)
            })
            menu.addItem(.separator())
        }

        let setup = coordinator.currentSetup
        menu.addItem(info(setup?.title ?? "No display"))
        var status = "\(coordinator.trackedCount) window(s) remembered"
        if coordinator.pendingCount > 0 { status += ", \(coordinator.pendingCount) waiting on another desktop" }
        menu.addItem(info(status))
        menu.addItem(info(coordinator.lastEvent))
        menu.addItem(.separator())

        menu.addItem(ActionItem("Pause", checked: coordinator.paused) { [unowned self] in
            coordinator.setPaused(!coordinator.paused)
        })
        menu.addItem(ActionItem("Re-apply Last Restore", enabled: coordinator.canReapply) { [unowned self] in
            coordinator.reapplyLastRestore()
        })
        menu.addItem(ActionItem("Undo Last Restore", enabled: coordinator.canUndo) { [unowned self] in
            coordinator.undoLastRestore()
        })
        menu.addItem(.separator())

        menu.addItem(submenu("Setups", items: setupItems()))
        menu.addItem(submenu("Excluded Apps", items: excludedItems()))
        menu.addItem(ActionItem("Launch at Login", checked: SMAppService.mainApp.status == .enabled) {
            do {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                } else {
                    try SMAppService.mainApp.register()
                }
            } catch {
                Log.write("launch at login failed: \(error.localizedDescription)")
            }
        })
        menu.addItem(ActionItem("Show Log") {
            NSWorkspace.shared.activateFileViewerSelecting([Log.url])
        })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Quit DisplayMemory") { NSApp.terminate(nil) })
    }

    private func info(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    private func submenu(_ title: String, items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu()
        menu.autoenablesItems = false
        items.forEach { menu.addItem($0) }
        item.submenu = menu
        return item
    }

    /// One entry per remembered setup, each with a Forget action.
    private func setupItems() -> [NSMenuItem] {
        let setups = coordinator.setups
        guard !setups.isEmpty else { return [info("None yet")] }
        return setups.map { setup in
            let current = setup.key == coordinator.currentKey
            let label = "\(setup.title) - \(setup.windows.count) window(s)" + (current ? " (current)" : "")
            return submenu(label, items: [
                ActionItem("Forget This Setup") { [unowned self] in coordinator.forget(setupKey: setup.key) },
            ])
        }
    }

    /// Running apps, ticked when DisplayMemory should leave their windows alone.
    private func excludedItems() -> [NSMenuItem] {
        let excluded = coordinator.excludedApps
        var names: [String: String] = [:]
        for app in NSWorkspace.shared.runningApplications where app.activationPolicy == .regular {
            if let id = app.bundleIdentifier { names[id] = app.localizedName ?? id }
        }
        for id in excluded where names[id] == nil { names[id] = id }
        let sorted = names.sorted { $0.value.localizedCaseInsensitiveCompare($1.value) == .orderedAscending }
        return sorted.map { id, name in
            ActionItem(name, checked: excluded.contains(id)) { [unowned self] in
                coordinator.setExcluded(id, !excluded.contains(id))
            }
        }
    }
}
