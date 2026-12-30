import AppKit

/// When the vault has to close on a Mac: the Mac sleeps, its screen is locked or another person takes it,
/// and, through `AppModel.watchIdle`, when nobody has touched this app for long enough.
@MainActor final class Guard {
    static let shared = Guard()
    private var watching = false

    func watch(_ model: AppModel, _ onUse: @escaping @MainActor () -> Void) {
        guard !watching else { return }
        watching = true
        NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { event in
            model.used()
            onUse()
            return event
        }
        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.willSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { _ in Task { @MainActor in await model.phoneLocked() } }
        }
        // The system has no public name for this one; every password manager on a Mac listens to it.
        DistributedNotificationCenter.default().addObserver(forName: .init("com.apple.screenIsLocked"), object: nil, queue: .main) { _ in
            Task { @MainActor in await model.phoneLocked() }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didResignActiveNotification, object: nil, queue: .main) { _ in
            Task { @MainActor in if !SecretGate.shared.asksFinger { await model.left() } }
        }
    }
}
