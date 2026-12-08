import AppKit
import CoreGraphics
import DisplayMemoryCore

struct LiveDisplay {
    let id: CGDirectDisplayID
    let info: DisplayInfo
    let bounds: CGRect

    var frame: DisplayFrame { DisplayFrame(uuid: info.uuid, frame: Rect(bounds), usable: usable) }

    /// The screen minus menu bar and Dock, in the same top-left coordinates as `bounds`.
    private var usable: Rect? {
        guard let primary = NSScreen.screens.first,
              let screen = NSScreen.screens.first(where: {
                  ($0.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value == id
              }) else { return nil }
        let v = screen.visibleFrame
        return Rect(x: Double(v.origin.x), y: Double(primary.frame.height - v.origin.y - v.height),
                    w: Double(v.width), h: Double(v.height))
    }
}

extension Rect {
    init(_ r: CGRect) {
        self.init(x: Double(r.origin.x), y: Double(r.origin.y),
                  w: Double(r.size.width), h: Double(r.size.height))
    }

    var cg: CGRect { CGRect(x: x, y: y, width: w, height: h) }
}

/// Reads and applies display resolution and arrangement using CoreGraphics.
enum DisplayManager {
    /// Active displays, leaving out any that only mirror another one.
    static func displays() -> [LiveDisplay] {
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(0, nil, &count) == .success, count > 0 else { return [] }
        var ids = [CGDirectDisplayID](repeating: 0, count: Int(count))
        guard CGGetActiveDisplayList(count, &ids, &count) == .success else { return [] }

        return ids.prefix(Int(count)).compactMap { id in
            guard CGDisplayMirrorsDisplay(id) == kCGNullDirectDisplay,
                  let cfUUID = CGDisplayCreateUUIDFromDisplayID(id)?.takeRetainedValue(),
                  let uuid = CFUUIDCreateString(nil, cfUUID) as String? else { return nil }
            let info = DisplayInfo(uuid: uuid, name: name(of: id), isBuiltin: CGDisplayIsBuiltin(id) != 0)
            return LiveDisplay(id: id, info: info, bounds: CGDisplayBounds(id))
        }
    }

    static func key(for displays: [LiveDisplay]) -> String {
        Layout.setupKey(displays.map(\.info.uuid))
    }

    private static func name(of id: CGDirectDisplayID) -> String {
        let key = NSDeviceDescriptionKey("NSScreenNumber")
        for screen in NSScreen.screens {
            if let number = screen.deviceDescription[key] as? NSNumber, number.uint32Value == id {
                return screen.localizedName
            }
        }
        return CGDisplayIsBuiltin(id) != 0 ? "Built-in Display" : "Display"
    }

    private static func spec(_ mode: CGDisplayMode) -> DisplayModeSpec {
        DisplayModeSpec(width: mode.width, height: mode.height,
                        pixelWidth: mode.pixelWidth, pixelHeight: mode.pixelHeight,
                        refresh: mode.refreshRate)
    }

    static func currentConfigs(_ displays: [LiveDisplay]) -> [DisplayConfig] {
        displays.compactMap { d in
            guard let mode = CGDisplayCopyDisplayMode(d.id) else { return nil }
            return DisplayConfig(uuid: d.info.uuid, mode: spec(mode),
                                 originX: Int(d.bounds.origin.x), originY: Int(d.bounds.origin.y),
                                 isMain: CGDisplayIsMain(d.id) != 0)
        }
    }

    /// The display's own mode matching a saved resolution, closest refresh rate first.
    private static func findMode(_ id: CGDirectDisplayID, matching want: DisplayModeSpec) -> CGDisplayMode? {
        let options = [kCGDisplayShowDuplicateLowResolutionModes: kCFBooleanTrue] as CFDictionary
        guard let all = CGDisplayCopyAllDisplayModes(id, options) as? [CGDisplayMode] else { return nil }
        return all
            .filter { $0.isUsableForDesktopGUI() && spec($0).sameResolution(as: want) }
            .min { abs($0.refreshRate - want.refresh) < abs($1.refreshRate - want.refresh) }
    }

    /// Puts resolution and arrangement back to what was saved for this setup.
    ///
    /// Only acts when every connected display has a saved config. A display's
    /// mode is changed only when its resolution differs, so a refresh rate the
    /// system has since improved (e.g. a better cable) is never forced back down.
    /// Returns true if anything was changed.
    @discardableResult
    static func apply(_ saved: [DisplayConfig], to displays: [LiveDisplay]) -> Bool {
        let current = currentConfigs(displays)
        guard !saved.isEmpty, displays.count == current.count,
              displays.allSatisfy({ d in saved.contains { $0.uuid == d.info.uuid } }) else { return false }

        var modeChanges: [(CGDirectDisplayID, CGDisplayMode)] = []
        var originChanged = false
        for d in displays {
            guard let want = saved.first(where: { $0.uuid == d.info.uuid }),
                  let have = current.first(where: { $0.uuid == d.info.uuid }) else { continue }
            if !want.mode.sameResolution(as: have.mode), let mode = findMode(d.id, matching: want.mode) {
                modeChanges.append((d.id, mode))
            }
            if want.originX != have.originX || want.originY != have.originY { originChanged = true }
        }
        guard !modeChanges.isEmpty || (originChanged && displays.count > 1) else { return false }

        var config: CGDisplayConfigRef?
        guard CGBeginDisplayConfiguration(&config) == .success, let config else { return false }
        for (id, mode) in modeChanges {
            CGConfigureDisplayWithDisplayMode(config, id, mode, nil)
        }
        if displays.count > 1 {
            // The display placed at 0,0 becomes the main one (menu bar and Dock).
            for d in displays {
                if let want = saved.first(where: { $0.uuid == d.info.uuid }) {
                    CGConfigureDisplayOrigin(config, d.id, Int32(want.originX), Int32(want.originY))
                }
            }
        }
        let result = CGCompleteDisplayConfiguration(config, .permanently)
        if result != .success {
            Log.write("display config apply failed: \(result.rawValue)")
            return false
        }
        Log.write("display config applied: \(modeChanges.count) resolution change(s), arrangement \(originChanged ? "restored" : "unchanged")")
        return true
    }
}
