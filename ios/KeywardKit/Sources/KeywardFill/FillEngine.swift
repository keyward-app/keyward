#if os(macOS)
import Foundation
import os
import Synchronization

/// Lines about what was seen and done. Never a secret, a full address or a window's title in them.
public typealias FillLog = @Sendable (String) -> Void

/// Fills an item into whatever application is in front: `pressed` at the hotkey, before our own window
/// shows, then `fill` once the person has picked. Works off the main thread, one thing at a time.
public final class FillEngine: Sendable {
    public static let systemLog: FillLog = { line in Logger(subsystem: "keyward", category: "autofill").info("\(line, privacy: .public)") }

    private let screen: any FillScreen
    private let keyboard: any FillKeyboard
    private let access: any FillAccess
    private let pace: any FillPace
    private let ownPID: pid_t
    private let log: FillLog
    private let queue = DispatchQueue(label: "keyward.fill", qos: .userInitiated)
    private let lastPress = Mutex<TimeInterval?>(nil)

    public init(screen: any FillScreen = SystemScreen(), keyboard: any FillKeyboard = SystemKeyboard(), access: any FillAccess = SystemAccess(),
                pace: any FillPace = SystemPace(), ownPID: pid_t = getpid(), log: @escaping FillLog = FillEngine.systemLog) {
        self.screen = screen
        self.keyboard = keyboard
        self.access = access
        self.pace = pace
        self.ownPID = ownPID
        self.log = log
    }

    /// What is in front, or nil when the press means nothing: a repeat within a second, keyward itself in
    /// front, or no place to type. On nil show nothing and keep the context of the press before.
    public func pressed() async -> FillContext? {
        let now = pace.now()
        let isRepeat = lastPress.withLock { last in
            // A held key repeats dozens of times a second, and each look goes through other processes.
            if let before = last, now - before < 1 { return true }
            last = now
            return false
        }
        if isRepeat { return nil }
        return await onQueue { [self] in look() }
    }

    private func look() -> FillContext? {
        let app = screen.front() ?? FrontApp(name: "", bundleID: "", pid: 0)
        guard app.pid != ownPID else {
            log("the key was skipped: keyward itself is in front")
            return nil
        }
        let context = ScreenReader(screen: screen, pace: pace).context(of: app, withLogin: true)
        log("in front: \(app.bundleID), \(context.domain ?? "no address"), \(context.field.map { "\($0.kind) \($0.role), \($0.cells) boxes, login form: \($0.login != nil)" } ?? "no field")")
        if access.isGranted, context.hasNowhereToType {
            log("the key was skipped: the focus is not on a field")
            return nil
        }
        return context
    }

    /// Types `values` where `context` was taken. `hide` takes our own window away: it is called once
    /// nothing is left to refuse, and the keyboard goes back to the application only after it.
    public func fill(_ values: FillValues, into context: FillContext, submit: Bool = false, hide: @MainActor () -> Void) async throws(FillError) {
        do throws(FillError) {
            guard access.isGranted else { throw FillError.noAccess }
            guard context.pid > 0, context.pid != ownPID else { throw FillError.noTarget }
            if values.mode == .both, context.field?.login == nil { throw FillError.noLoginForm }
            log("filling: \(values.mode.plain), submit: \(submit)")
            await hide()
            let typist = Typist(screen: screen, keyboard: keyboard, pace: pace, log: log, target: context)
            try await onQueue { Result { () throws(FillError) in try typist.run(values, submit: submit) } }.get()
            log("typed")
        } catch {
            log("not filled: \(error)")
            throw error
        }
    }

    private func onQueue<T: Sendable>(_ work: @escaping @Sendable () -> T) async -> T {
        await withCheckedContinuation { done in queue.async { done.resume(returning: work()) } }
    }
}
#endif
