import AppKit
import KeywardDaemon
import KeywardKit
import KeywardPlugins
import UserNotifications

/// What the app tells the daemon's session, and the plugins' messages on their way to the notification centre.
@MainActor final class DaemonLink: NSObject, UNUserNotificationCenterDelegate {
    static let shared = DaemonLink()
    private var hasJoined = false

    func join(_ model: AppModel, _ plugins: PluginDesk) {
        guard !hasJoined else { return }
        hasJoined = true
        let session = plugins.session
        model.onOpen = { account, password in
            Task {
                guard let account else { await session.appLocked(); return }
                await session.appUnlocked(DaemonAccount(email: account.email, server: account.server), password: password)
            }
        }
        // The daemon stays open: ssh works through it.
        follow { model.phase } _: { phase in if phase != .unlocked { Task { await session.appLocked() } } }
        NotificationCenter.default.addObserver(forName: NSApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in Task { @MainActor in await session.refresh() } }
        UNUserNotificationCenter.current().delegate = self
        Task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                await carry(session, plugins.hub)
            }
        }
    }

    /// Only what can be shown is taken: the queue is emptied by reading it.
    private func carry(_ session: DaemonSession, _ hub: PluginHub) async {
        guard session.state == .open, !DaemonSession.tauriAppRuns() else { return }
        let center = UNUserNotificationCenter.current()
        switch await center.notificationSettings().authorizationStatus {
        case .authorized, .provisional: break
        // Asked for once there is a plugin that may have something to say.
        case .notDetermined: guard hub.plugins.contains(where: { $0.isEnabled && $0.permissions.contains(.notices) }), (try? await center.requestAuthorization(options: [.alert, .sound])) == true else { return }
        default: return
        }
        for notice in await session.takeNotices() {
            let content = UNMutableNotificationContent()
            (content.title, content.body, content.sound) = (hub.render(notice.title), hub.render(notice.body), .default)
            try? await center.add(UNNotificationRequest(identifier: UUID().uuidString, content: content, trigger: nil))
        }
    }

    /// The system shows nothing of the app in front unless told to.
    nonisolated func userNotificationCenter(_: UNUserNotificationCenter, willPresent _: UNNotification) async -> UNNotificationPresentationOptions { [.banner, .list, .sound] }
}

extension AppWord {
    @MainActor var said: String {
        switch self {
        case .daemonAbsent: String(spoken: "There is no keyward service on this Mac.")
        case .daemonNotOurs: String(spoken: "This app and the keyward service do not recognise each other’s signature.")
        case .daemonTooOld: String(spoken: "The keyward service is older than this app.")
        case .daemonSilent: String(spoken: "The keyward service did not answer in time.")
        case .channelFailed: String(spoken: "The connection to the keyward service broke.")
        case .answerUnreadable: String(spoken: "The answer cannot be read.")
        case .actionUncertain: String(spoken: "The connection broke while this was being done. It may have been done: look before you repeat it.")
        case .vaultLocked: String(spoken: "Vault is locked")
        case .pluginOff: String(spoken: "The plugin is turned off.")
        }
    }
}
