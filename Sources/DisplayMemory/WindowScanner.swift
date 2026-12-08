import AppKit
import ApplicationServices
import DisplayMemoryCore

/// Maps an Accessibility window to its window server number. This is the one
/// undocumented call the app uses; it has been stable for many macOS releases
/// and is what lets a window be recognised regardless of its title.
@_silgen_name("_AXUIElementGetWindow")
private func _AXUIElementGetWindow(_ element: AXUIElement, _ windowID: UnsafeMutablePointer<CGWindowID>) -> AXError

struct AXWindow {
    let id: UInt32
    let bundleID: String
    let profile: String?
    let frame: Rect
    let element: AXUIElement

    var live: LiveWindow { LiveWindow(windowID: id, bundleID: bundleID, profile: profile, frame: frame) }
}

/// Reads and moves windows. Reading titles happens only in memory, to work out
/// a browser profile; titles are never stored or logged.
final class WindowScanner {
    static var isTrusted: Bool { AXIsProcessTrusted() }

    static func promptForAccess() {
        let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
        _ = AXIsProcessTrustedWithOptions([key: true] as CFDictionary)
    }

    /// Every window of a regular app that the window server knows about, on any desktop.
    func serverWindows() -> [UInt32: ServerWindow] {
        guard let list = CGWindowListCopyWindowInfo([.optionAll, .excludeDesktopElements], kCGNullWindowID)
            as? [[String: Any]] else { return [:] }
        var bundleByPID: [pid_t: String?] = [:]
        var out: [UInt32: ServerWindow] = [:]
        for entry in list {
            guard (entry[kCGWindowLayer as String] as? NSNumber)?.intValue == 0,
                  let id = (entry[kCGWindowNumber as String] as? NSNumber)?.uint32Value,
                  let pid = (entry[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value,
                  let boundsDict = entry[kCGWindowBounds as String] as? NSDictionary,
                  let bounds = CGRect(dictionaryRepresentation: boundsDict) else { continue }
            guard bounds.width >= 50, bounds.height >= 50 else { continue }
            if bundleByPID[pid] == nil {
                // Only apps with a Dock presence have windows worth remembering.
                let app = NSRunningApplication(processIdentifier: pid)
                bundleByPID[pid] = app?.activationPolicy == .regular ? app?.bundleIdentifier : nil
            }
            guard let bundle = bundleByPID[pid] ?? nil else { continue }
            out[id] = ServerWindow(bundleID: bundle, frame: Rect(bounds))
        }
        return out
    }

    /// Standard windows on the current desktop, skipping full-screen ones.
    func visibleWindows(excluding excluded: Set<String>) -> [AXWindow] {
        let me = ProcessInfo.processInfo.processIdentifier
        var out: [AXWindow] = []
        for app in NSWorkspace.shared.runningApplications {
            guard app.activationPolicy == .regular, app.processIdentifier != me,
                  let bundle = app.bundleIdentifier, !excluded.contains(bundle) else { continue }
            let axApp = AXUIElementCreateApplication(app.processIdentifier)
            // Keeps one unresponsive app from stalling the scan.
            AXUIElementSetMessagingTimeout(axApp, 0.25)
            guard let windows: [AXUIElement] = attribute(axApp, kAXWindowsAttribute) else { continue }
            for window in windows {
                guard let subrole: String = attribute(window, kAXSubroleAttribute),
                      subrole == kAXStandardWindowSubrole,
                      (attribute(window, "AXFullScreen") as Bool?) != true,
                      let frame = frame(of: window) else { continue }
                var id: CGWindowID = 0
                guard _AXUIElementGetWindow(window, &id) == .success, id != 0 else { continue }
                let title: String = attribute(window, kAXTitleAttribute) ?? ""
                out.append(AXWindow(id: id, bundleID: bundle,
                                    profile: Layout.browserProfile(bundleID: bundle, title: title),
                                    frame: frame, element: window))
            }
        }
        return out
    }

    /// Size, then position, then size again: the first size lets the window fit
    /// on its new display, the second corrects any clamping from the move.
    func setFrame(_ element: AXUIElement, to rect: Rect) {
        var size = CGSize(width: rect.w, height: rect.h)
        var point = CGPoint(x: rect.x, y: rect.y)
        guard let sizeValue = AXValueCreate(.cgSize, &size),
              let pointValue = AXValueCreate(.cgPoint, &point) else { return }
        AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue)
        AXUIElementSetAttributeValue(element, kAXPositionAttribute as CFString, pointValue)
        AXUIElementSetAttributeValue(element, kAXSizeAttribute as CFString, sizeValue)
    }

    /// Where a window is right now, or nil if it has gone.
    func currentFrame(_ element: AXUIElement) -> Rect? { frame(of: element) }

    // MARK: Accessibility helpers

    private func attribute<T>(_ element: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    private func axValue(_ element: AXUIElement, _ name: String) -> AXValue? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(element, name as CFString, &value) == .success,
              let value, CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }

    private func frame(of window: AXUIElement) -> Rect? {
        guard let positionValue = axValue(window, kAXPositionAttribute),
              let sizeValue = axValue(window, kAXSizeAttribute) else { return nil }
        var point = CGPoint.zero
        var size = CGSize.zero
        guard AXValueGetValue(positionValue, .cgPoint, &point),
              AXValueGetValue(sizeValue, .cgSize, &size),
              size.width > 0, size.height > 0 else { return nil }
        return Rect(CGRect(origin: point, size: size))
    }
}
