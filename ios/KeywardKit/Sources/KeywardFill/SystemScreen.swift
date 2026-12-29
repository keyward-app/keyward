#if os(macOS)
import AppKit
import ApplicationServices

public struct SystemAccess: FillAccess {
    public init() {}

    public var isGranted: Bool { AXIsProcessTrusted() }

    /// The key is `kAXTrustedCheckOptionPrompt`, which Swift 6 will not read: it is a global variable.
    public func ask() { _ = AXIsProcessTrustedWithOptions(["AXTrustedCheckOptionPrompt": true] as CFDictionary) }

    public func openSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility") else { return }
        NSWorkspace.shared.open(url)
    }
}

public struct SystemPace: FillPace {
    public init() {}
    public func now() -> TimeInterval { ProcessInfo.processInfo.systemUptime }
    public func pause(_ milliseconds: Int) { Thread.sleep(forTimeInterval: Double(milliseconds) / 1000) }
}

public struct SystemScreen: FillScreen {
    public init() {}

    public func front() -> FrontApp? {
        NSWorkspace.shared.frontmostApplication.map {
            FrontApp(name: $0.localizedName ?? "", bundleID: $0.bundleIdentifier ?? "", pid: $0.processIdentifier)
        }
    }

    public func activate(_ pid: pid_t) {
        guard pid > 0, let app = NSRunningApplication(processIdentifier: pid) else { return }
        // Since macOS 14 an application is let in front by the one that has it.
        DispatchQueue.main.sync { NSApplication.shared.yieldActivation(to: app) }
        app.activate()
    }

    public func wake(_ pid: pid_t) {
        for name in ["AXEnhancedUserInterface", "AXManualAccessibility"] { set(AXUIElementCreateApplication(pid), name) }
    }

    public func focused(in pid: pid_t) -> ScreenElement? {
        guard pid > 0 else { return nil }
        return element(copy(AXUIElementCreateApplication(pid), kAXFocusedUIElementAttribute))
    }

    public func windows(of pid: pid_t) -> [ScreenElement] { pid > 0 ? elements(AXUIElementCreateApplication(pid), kAXWindowsAttribute) : [] }
    public func text(_ element: ScreenElement, _ attribute: ScreenText) -> String { copy(ax(element), attribute.rawValue) as? String ?? "" }
    public func address(_ element: ScreenElement) -> String? { (copy(ax(element), kAXURLAttribute) as? URL)?.absoluteString }
    public func parent(_ element: ScreenElement) -> ScreenElement? { self.element(copy(ax(element), kAXParentAttribute)) }
    public func children(_ element: ScreenElement) -> [ScreenElement] { elements(ax(element), kAXChildrenAttribute) }

    public func origin(_ element: ScreenElement) -> CGPoint? {
        var point = CGPoint.zero
        return value(element, kAXPositionAttribute).flatMap { AXValueGetValue($0, .cgPoint, &point) ? point : nil }
    }

    public func size(_ element: ScreenElement) -> CGSize? {
        var size = CGSize.zero
        return value(element, kAXSizeAttribute).flatMap { AXValueGetValue($0, .cgSize, &size) ? size : nil }
    }

    public func focus(_ element: ScreenElement) -> Bool { set(ax(element), kAXFocusedAttribute) }

    public func raise(_ element: ScreenElement) -> Bool {
        set(ax(element), kAXMainAttribute)
        set(ax(element), kAXFocusedAttribute)
        return AXUIElementPerformAction(ax(element), kAXRaiseAction as CFString) == .success
    }

    /// An address is no secret, so it may travel through another process.
    public func tabAddress(_ bundleID: String) -> String? {
        guard let script = PageAddress.script(for: bundleID) else { return nil }
        let process = Process(), out = Pipe()
        process.executableURL = URL(filePath: "/usr/bin/osascript")
        process.arguments = ["-e", script]
        process.standardOutput = out
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil, let data = try? out.fileHandleForReading.readToEnd() else { return nil }
        process.waitUntilExit()
        let url = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        return process.terminationStatus == 0 && url.contains("://") ? url : nil
    }

    // MARK: Accessibility

    private func ax(_ element: ScreenElement) -> AXUIElement { element.raw.base as! AXUIElement }

    private func copy(_ element: AXUIElement, _ name: String) -> CFTypeRef? {
        var out: CFTypeRef?
        return AXUIElementCopyAttributeValue(element, name as CFString, &out) == .success ? out : nil
    }

    @discardableResult private func set(_ element: AXUIElement, _ name: String) -> Bool {
        AXUIElementSetAttributeValue(element, name as CFString, kCFBooleanTrue) == .success
    }

    private func element(_ value: CFTypeRef?) -> ScreenElement? {
        guard let value, CFGetTypeID(value) == AXUIElementGetTypeID() else { return nil }
        return ScreenElement(value as! AXUIElement)
    }

    private func elements(_ element: AXUIElement, _ name: String) -> [ScreenElement] {
        (copy(element, name) as? [AnyObject] ?? []).compactMap { self.element($0) }
    }

    private func value(_ element: ScreenElement, _ name: String) -> AXValue? {
        guard let value = copy(ax(element), name), CFGetTypeID(value) == AXValueGetTypeID() else { return nil }
        return (value as! AXValue)
    }
}
#endif
