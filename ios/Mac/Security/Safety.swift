import KeywardDesk
import KeywardKit
import Observation

/// The health of the open vault, made anew off the main thread once for every snapshot.
@MainActor @Observable final class Safety {
    private(set) var health: VaultHealth?
    @ObservationIgnored private var making: Task<Void, Never>?

    func take(_ snapshot: Snapshot?) {
        making?.cancel()
        // Nothing of a closed vault stays.
        guard let items = snapshot?.items else { health = nil; return }
        making = Task {
            let made = await Task.detached(priority: .utility) { VaultHealth(items) }.value
            if !Task.isCancelled { health = made }
        }
    }

    func board(_ model: AppModel) -> SecurityBoard? { health.map { SecurityBoard($0, model.shown) } }
}
