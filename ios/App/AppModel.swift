import KeywardKit
import LocalAuthentication
import SwiftUI

@MainActor @Observable
final class AppModel {
    enum Phase: Equatable { case signedOut, locked, unlocked }

    struct Profile: Identifiable {
        let slot: String
        let account: Account
        var id: String { slot }
    }

    /// The place for an account that is being added.
    struct NewAccount: Identifiable { let id: String }

    private(set) var profiles: [Profile] = []
    private(set) var slot = Shared.slot
    var adding: NewAccount?
    /// Those already opened switch without a password; `lock` closes them all.
    private var vaults: [String: Vault] = [:]

    private(set) var phase = Phase.signedOut {
        didSet {
            guard phase != .unlocked else { return }
            leaving()
            files.clear()
        }
    }
    /// A KeePass file opened for reading. In memory only: every way out of the unlocked app closes it.
    var keepass: KeePassSession?
    var keepassFiles = KeePassFile.kept { didSet { KeePassFile.kept = keepassFiles } }
    @ObservationIgnored private(set) lazy var files = ItemFiles(model: self)
    private(set) var account: Account?
    /// What the server holds, with the moves it has not confirmed yet already made.
    private(set) var snapshot: Snapshot? { didSet { version += 1 } }
    /// Another for every snapshot.
    @ObservationIgnored private(set) var version = 0
    enum Move { case folder(String?), vault(Snapshot.Named?), name(String), trash, restore, erase }
    private var moves: [(number: Int, item: String, move: Move)] = []
    private var moveCount = 0
    private var moving: Task<Void, Never>?
    private var running: Task<Void, Never>?
    var syncing: Bool { running != nil }
    private(set) var hasPIN = false
    private(set) var syncedAt: Date?
    private(set) var biometricOn = false
    /// The chip made no key for Touch ID: the person is asked whether to go on without it.
    var chipRefused = false
    /// Opening the app asks for a face at once; locking it by hand does not.
    private(set) var asksOnOpen = true
    var offersBiometric = false
    /// The recovery phrase as of the last sync; nil where there is none to have.
    private(set) var recovery: RecoveryKeyState?
    /// Asked for once after an unlock.
    var showsRecoveryGate = false
    private var recoveryGateOffered = false
    /// The words of a phrase are on a screen outside the vault.
    var typesPhrase = false
    var problem: String?

    private(set) var vault: Vault?
    /// Told of every opened account, with the master password when it was just typed and nothing when the false vault opens. It is not kept here.
    @ObservationIgnored var onOpen: ((Account?, String?) -> Void)?
    /// Told whenever the open vault closes or gives way to another.
    @ObservationIgnored var onLeave: (() -> Void)?
    private var leftAt: Date?
    /// Some account was signed out by time before the first screen.
    private var leftAtLaunch = false
    /// The last touch or typed letter.
    /// Changes with every key, click and step of the wheel, and nothing shows it.
    @ObservationIgnored private var usedAt = Date.now
    var joined: String?
    /// The address the account that has just left is signed in with from now on.
    var movedTo: String?
    /// The account to come back to from the false vault.
    private var homeSlot = Shared.slot

    var items: [Item] { snapshot?.items.filter { !$0.isTrashed } ?? [] }
    /// Ids only, newest first.
    private var recent: [String] = []

    func noteOpened(_ id: String) {
        recent = Array(([id] + recent.filter { $0 != id }).prefix(48))
        Shared.defaults.set(recent, forKey: Shared.key("opened"))
    }

    private var spaceID: String?

    /// Whose items the home shows. An organization that is gone gives way to the personal ones.
    var space: Space {
        get {
            guard let organizations = snapshot?.organizations, !organizations.isEmpty else { return .all }
            if spaceID == Space.allID { return .all }
            return organizations.first { $0.id == spaceID }.map(Space.organization) ?? .personal
        }
        set {
            spaceID = newValue.id
            Shared.defaults.set(spaceID, forKey: Shared.key("space"))
        }
    }

    /// Items of the chosen space, thrown away ones included.
    private var spaceItems: [Item] {
        let all = snapshot?.items ?? []
        switch space {
        case .all: return all
        case .personal: return all.filter { $0.organizationID == nil }
        case .organization(let organization): return all.filter { $0.organizationID == organization.id }
        }
    }

    var shown: [Item] { spaceItems.filter { !$0.isTrashed } }
    /// One for every space: it is opened from the settings.
    var trash: [Item] { snapshot?.items.filter(\.isTrashed) ?? [] }

    /// Favourites, then what was opened last, then what was changed last.
    func byUse(_ items: [Item]) -> [Item] {
        let place = Dictionary(uniqueKeysWithValues: recent.enumerated().map { ($1, $0) })
        struct Ranked {
            let item: Item
            let rank: Int
            let changed: String
        }
        let ranked: [Ranked] = items.map { item in
            let opened = place[item.id] ?? 1000
            return Ranked(item: item, rank: item.isFavorite ? opened - 10_000 : opened, changed: item.changed)
        }
        return ranked.sorted { $0.rank == $1.rank ? $0.changed > $1.changed : $0.rank < $1.rank }.map(\.item)
    }

    init() {
        do {
            for slot in Shared.toSignOut(launch: true) {
                leftAtLaunch = true
                try Shared.signOutByTime(slot)
            }
            slot = Shared.slot
            homeSlot = slot
            profiles = try Shared.slots.compactMap { slot in try Shared.storage(slot).account().map { Profile(slot: slot, account: $0) } }
            guard let profile = profiles.first(where: { $0.slot == slot }) ?? profiles.first else { return }
            try take(profile)
            phase = .locked
        } catch { problem = describe(error) }
    }

    private func leaving() {
        onLeave?()
        closeKeePass()
    }

    func closeKeePass() {
        keepass?.close()
        keepass = nil
        AttachmentTempStore.shared.cleanup()
    }

    func start() async {
        AttachmentTempStore.shared.cleanup()
        hasPIN = await vault?.hasPIN ?? false
        if phase == .signedOut || leftAtLaunch {
            await AutoFillIndex.clear()
            await SiteIcons.shared.forget()
        }
        #if DEBUG
        await autoSignInForUITesting()
        keepass = KeePassSession.forUITesting()
        if let path = UserDefaults.standard.string(forKey: "kwKdbxAdd") { await openKeePass(.success(URL(fileURLWithPath: path))) }
        #endif
    }

    #if DEBUG
    /// Test seam: `-kwServer <url> -kwEmail <e> -kwPassword <p>` signs in on launch.
    private func autoSignInForUITesting() async {
        let d = UserDefaults.standard
        guard phase == .signedOut,
              let srv = d.string(forKey: "kwServer"),
              let email = d.string(forKey: "kwEmail"),
              let pass = d.string(forKey: "kwPassword") else { return }
        do {
            let server = try Server(selfHosted: srv)
            if case .done(let vault) = try await Vault.signIn(storage: Shared.storage, server: server, email: email, password: pass, second: nil, newDeviceCode: nil) {
                await signedIn(vault)
            }
        } catch { problem = describe(error) }
    }
    #endif

    func signedIn(_ vault: Vault, slot: String = Shared.slot) async {
        // The form was closed while the server was answering.
        if slot != self.slot, adding?.id != slot { try? Shared.forget(slot); return }
        do {
            guard let account = try Shared.storage(slot).account() else { throw VaultError.damaged }
            // Signed in once more: the fresh session takes the old one's place.
            for old in profiles where old.slot != slot && old.account.id == account.id && old.account.server == account.server {
                await vaults.removeValue(forKey: old.slot)?.lock()
                Shared.keepPlainRule(of: old.account, old.slot)
                try Shared.forget(old.slot)
                profiles.removeAll { $0.slot == old.slot }
            }
            let profile = Profile(slot: slot, account: account)
            profiles.removeAll { $0.slot == slot }
            profiles.append(profile)
            Shared.slots = profiles.map(\.slot)
            vaults[slot] = vault
            adding = nil
            try take(profile)
            Shared.welcomeBack(account, slot)
        } catch { problem = describe(error); return }
        await SiteIcons.shared.forget()
        await opened()
    }

    private func take(_ profile: Profile) throws {
        onLeave?()
        let vault = try vaults[profile.slot] ?? Vault(storage: Shared.storage(profile.slot), account: profile.account)
        vaults[profile.slot] = vault
        self.vault = vault
        if slot != Wipe.decoy { homeSlot = slot }
        slot = profile.slot
        if slot != Wipe.decoy { Shared.slot = slot }
        account = profile.account
        snapshot = nil
        running = nil
        offersBiometric = false
        biometricOn = Shared.defaults.bool(forKey: Shared.key("biometric", slot))
        syncedAt = Shared.defaults.object(forKey: Shared.key("syncedAt")) as? Date
        recent = Shared.defaults.stringArray(forKey: Shared.key("opened")) ?? []
        spaceID = Shared.defaults.string(forKey: Shared.key("space"))
    }

    func use(_ profile: Profile) async {
        guard profile.slot != slot else { return }
        do { try take(profile) } catch { problem = describe(error); return }
        await SiteIcons.shared.forget()
        if await vault?.isUnlocked == true { return await opened() }
        await AutoFillIndex.clear()
        hasPIN = await vault?.hasPIN ?? false
        asksOnOpen = true
        phase = .locked
    }

    private var freeSlot: String { (1...).lazy.map(String.init).first { slot in !self.profiles.contains { $0.slot == slot } }! }

    func addAccount() {
        dropUnfinished()
        adding = NewAccount(id: freeSlot)
    }

    /// The keychain outlives a closed form and a deleted app.
    func dropUnfinished() {
        do { try Shared.forget(freeSlot) } catch { problem = describe(error) }
    }

    func unlock(password: String) async throws {
        if try await Wipe.isCode(password) { return try await spring(password) }
        let vault = vault
        try await Wipe.counting { try await vault?.unlock(password: password) }
        await opened(typed: password)
    }
    func unlock(pin: String) async throws {
        if try await Wipe.isCode(pin) { return try await spring(pin) }
        let vault = vault
        do { try await Wipe.counting { try await vault?.unlock(pin: pin) } } catch {
            if Wipe.isBait(pin) { return try await Wipe.run() }
            hasPIN = await vault?.hasPIN ?? false
            throw error
        }
        await opened()
    }
    func unlockBiometric() async throws {
        do { try await vault?.unlock(biometric: Shared.biometricContext()) } catch VaultError.notFound {
            // The system drops the key when the enrolled faces or fingers change.
            keepBiometric(false)
            Shared.defaults.removeObject(forKey: Shared.key("biometricOffered"))
            throw APIError.refused(String(spoken: "The faces or fingers on this phone have changed. Use your password, then turn this on again."))
        }
        await opened()
    }

    func takeAskOnOpen() -> Bool {
        defer { asksOnOpen = false }
        return asksOnOpen && biometricOn
    }

    private func opened(typed password: String? = nil) async {
        guard await vault?.isUnlocked == true else { return }
        Shared.noteUse(slot)
        await takeSecretRule()
        await reload()
        phase = .unlocked
        if inDecoy { onOpen?(nil, nil) } else { onOpen?(account, password) }
        hasPIN = await vault?.hasPIN ?? false
        if !biometricOn, Shared.biometry()?.ready == true, !Shared.defaults.bool(forKey: Shared.key("biometricOffered")) {
            Shared.defaults.set(true, forKey: Shared.key("biometricOffered"))
            offersBiometric = true
        }
        Task { await sync(ifChanged: true) }
    }

    private func reload() async {
        guard let vault else { return }
        do {
            let fresh = try await vault.snapshot()
            if vault === self.vault { snapshot = moved(fresh) }
        } catch { if vault === self.vault { problem = describe(error) } }
    }

    func lock() async {
        leaving()
        for vault in vaults.values { await vault.lock() }
        await closeDecoy()
        snapshot = nil
        offersBiometric = false
        recovery = nil
        showsRecoveryGate = false
        recoveryGateOffered = false
        if account != nil { phase = .locked }
    }

    /// The lock screen never shows the false vault.
    private func closeDecoy() async {
        await decoy?.lock()
        decoy = nil
        vaults[Wipe.decoy] = nil
        guard inDecoy, let home = profiles.first(where: { $0.slot == homeSlot }) ?? profiles.first else { return }
        do { try take(home) } catch { problem = describe(error) }
        hasPIN = await vault?.hasPIN ?? false
    }

    func lockByHand() async {
        asksOnOpen = false
        await lock()
    }

    /// The server has already ended the session, so a copy here that does not go away keeps nobody in the account.
    func emailChanged(to email: String) async {
        await signOut(anyway: true)
        movedTo = email
    }

    func signOut(anyway: Bool = false) async {
        leaving()
        if inDecoy { decoy = nil }
        // Before the settings of the slot go.
        if let account, !inDecoy { Shared.keepPlainRule(of: account, slot) }
        do { try await vault?.signOut() } catch { problem = describe(error); if !anyway { return } }
        await AutoFillIndex.clear()
        vaults[slot] = nil
        profiles.removeAll { $0.slot == slot }
        if let next = profiles.first {
            do { try Shared.forget(slot) } catch { problem = describe(error) }
            Shared.slots = profiles.map(\.slot)
            return await use(next)
        }
        dropDecoy()
        Shared.eraseDefaults(signedOut: true)
        await reset()
    }

    func wipe() async {
        do { try await Wipe.run() } catch { problem = describe(error) }
    }

    /// The code was given up: the real vaults go, the false one opens in their place.
    private func spring(_ code: String) async throws {
        guard let false_ = try Wipe.decoyVault() else { return try await Wipe.run() }
        try await false_.unlock(password: code)
        let filled = try await !false_.snapshot().items.isEmpty
        await false_.lock()
        try await Wipe.run(sparing: filled)
        guard filled, let account = try Shared.storage("").account() else { return }
        await reset(to: phase)
        let vault = try Vault(storage: Shared.storage(""), account: account)
        try await vault.unlock(password: code)
        if code.allSatisfy(\.isNumber) { try await vault.setPIN(code) }
        Shared.defaults.set(true, forKey: Shared.key("biometricOffered", ""))
        await signedIn(vault, slot: "")
    }

    private var decoy: Vault?
    var inDecoy: Bool { slot == Wipe.decoy }

    /// False when the code would be a real PIN or password of some account.
    func makeDecoy(email: String, code: String) async throws -> Bool {
        guard try await isFree(code) else { return false }
        guard let account else { throw VaultError.locked }
        try Shared.forget(Wipe.decoy)
        decoy = try await Vault.createLocal(storage: Shared.storage(Wipe.decoy), like: account, email: email, password: code)
        return true
    }

    /// Throws `badPassword` when the current code is wrong.
    func changeDecoy(from old: String, to code: String) async throws -> Bool {
        guard let vault = try Wipe.decoyVault() else { throw VaultError.notFound }
        try await vault.unlock(password: old)
        guard try await isFree(code) else { return false }
        try await vault.changeLocal(password: code)
        decoy = vault
        return true
    }

    private func isFree(_ code: String) async throws -> Bool {
        for profile in profiles {
            let vault = try vaults[profile.slot] ?? Vault(storage: Shared.storage(profile.slot), account: profile.account)
            if try await vault.isSecret(code) { return false }
        }
        return true
    }

    var decoyIsOpen: Bool { decoy != nil }

    /// The false vault in the usual screens, to be filled. The code is asked once until the app locks.
    func enterDecoy() async throws {
        guard let decoy, let account = try Shared.storage(Wipe.decoy).account() else { throw VaultError.notFound }
        vaults[Wipe.decoy] = decoy
        try take(Profile(slot: Wipe.decoy, account: account))
        Shared.defaults.set(true, forKey: Shared.key("biometricOffered"))
        await SiteIcons.shared.forget()
        await opened()
    }

    /// Copies into the false vault; the real one is only read.
    func copyToDecoy(_ chosen: [Item]) async throws {
        guard let decoy, let snapshot else { throw VaultError.locked }
        try await decoy.copyIn(chosen, folders: snapshot.folders)
    }

    func openDecoy(code: String) async throws {
        guard let vault = try Wipe.decoyVault() else { throw VaultError.notFound }
        try await vault.unlock(password: code)
        decoy = vault
    }

    func leaveDecoy() async {
        guard let home = profiles.first(where: { $0.slot == homeSlot }) ?? profiles.first else { return }
        await use(home)
    }

    func dropDecoy() {
        decoy = nil
        do { try Shared.forget(Wipe.decoy) } catch { problem = describe(error) }
    }

    /// The first screen, as after installing.
    func reset(to next: Phase = .signedOut) async {
        leaving()
        decoy = nil
        for vault in vaults.values { await vault.lock() }
        vaults = [:]
        profiles = []
        keepassFiles = []
        adding = nil
        running?.cancel()
        running = nil
        syncedAt = nil
        slot = ""
        await SiteIcons.shared.forget()
        biometricOn = false
        recent = []
        spaceID = nil
        hasPIN = false
        offersBiometric = false
        snapshot = nil
        vault = nil
        account = nil
        phase = next
    }

    /// Joins a sync already on its way. Its own task: a pull whose view redraws is cancelled, the sync is not.
    func sync(ifChanged: Bool = false) async {
        if let running { return await running.value }
        guard let vault else { return }
        let task = Task {
            do { try await vault.sync(ifChanged: ifChanged) } catch VaultError.locked { return } catch { if vault === self.vault { problem = describe(error) } }
            guard vault === self.vault else { return }
            syncedAt = .now
            Shared.defaults.set(syncedAt, forKey: Shared.key("syncedAt"))
            await reload()
            noteOrganizations()
            await AutoFillIndex.update(items)
            if vault === self.vault { await noteRecovery(vault) }
        }
        running = task
        await task.value
        if running == task { running = nil }
    }

    private func noteRecovery(_ vault: Vault) async {
        recovery = try? await vault.recoveryKeyState()
        guard let recovery else { return }
        if recovery.status == .active { showsRecoveryGate = false } else if !recoveryGateOffered { showsRecoveryGate = true }
        recoveryGateOffered = true
    }

    /// Runs a write and shows what the server now holds.
    /// `chosen` is for work begun before the account was switched.
    func write(in chosen: Vault? = nil, _ work: (Vault) async throws -> Void) async throws {
        guard let vault = chosen ?? vault else { throw VaultError.locked }
        try await work(vault)
        await settle(vault)
    }

    /// Part of them may have moved before a refusal, so what the server holds is shown either way.
    func moveItems(_ ids: [String], to collection: Snapshot.Named?) async throws {
        guard let vault else { throw VaultError.locked }
        do { try await vault.move(ids, toCollection: collection?.id) } catch { await settle(vault); throw error }
        await settle(vault)
    }

    /// Opens on the home at once.
    func createOrganization(_ name: String) async throws {
        var made: String?
        try await write { made = try await $0.createOrganization(name, collection: String(spoken: "General")) }
        guard let organization = snapshot?.organizations.first(where: { $0.id == made }) else { return }
        expectOrganization(organization.id)
        space = .organization(organization)
    }

    /// The warning about being added to one is not for those one made or joined.
    func expectOrganization(_ id: String) {
        let key = Shared.key("organizations")
        Shared.defaults.set((Shared.defaults.stringArray(forKey: key) ?? []) + [id], forKey: key)
    }

    /// As far as this account sees it, the trash included.
    func contents(of organization: Snapshot.Named) -> (items: Int, passkeys: Int, files: Int) {
        let inside = snapshot?.items.filter { $0.organizationID == organization.id } ?? []
        return (inside.count, inside.reduce(0) { $0 + $1.passkeys.count }, inside.reduce(0) { $0 + $1.attachments.count })
    }

    /// Shown at once, sent after: one by one, so that two quick moves of an item cannot change places.
    /// When the server refuses, the item goes back and the reason is told.
    func move(_ item: Item, _ move: Move) {
        guard let vault else { return }
        moveCount += 1
        let number = moveCount, before = moving
        moves.append((number, item.id, move))
        withAnimation(.snappy(duration: 0.25)) { snapshot = snapshot.map(moved) }
        moving = Task {
            await before?.value
            do {
                switch move {
                case .folder(let folder): try await vault.move(item.id, to: folder)
                case .vault(let collection): try await vault.move([item.id], toCollection: collection?.id)
                case .name(let name): try await vault.rename(item.id, to: name)
                case .trash: try await vault.trash(item.id)
                case .restore: try await vault.restore(item.id)
                case .erase: try await vault.deleteForever(item.id)
                }
            } catch { if vault === self.vault { problem = describe(error) } }
            moves.removeAll { $0.number == number }
            await settle(vault)
        }
    }

    private func moved(_ snapshot: Snapshot) -> Snapshot {
        moves.isEmpty ? snapshot : snapshot.replacing { item in
            moves.filter { $0.item == item.id }.reduce(Optional(item)) { item, change in
                switch change.move {
                case .folder(let folder): item?.placed(in: folder)
                case .vault(let collection): item?.moved(to: collection)
                case .name(let name): item?.named(name)
                case .trash: item?.thrownAway()
                case .restore: item?.takenBack()
                case .erase: nil
                }
            }
        }
    }

    private func settle(_ vault: Vault) async {
        await reload()
        if vault === self.vault, await vault.isBehind {
            problem = String(spoken: "Saved, but the new version did not load. Pull down to refresh.")
        }
        await AutoFillIndex.update(items)
    }

    func setBiometric(_ on: Bool, chipless: Bool = false) async {
        do {
            if on { try await Shared.confirmBiometry() }
            try await vault?.setBiometric(on, chipless: chipless)
            Shared.defaults.set(chipless, forKey: Shared.key("biometricChipless"))
            keepBiometric(on)
        } catch VaultError.chipRefused { chipRefused = true } catch LAError.userCancel, LAError.systemCancel, LAError.appCancel {} catch { problem = describe(error) }
    }

    private func keepBiometric(_ on: Bool) {
        biometricOn = on
        Shared.defaults.set(on, forKey: Shared.key("biometric"))
    }

    /// A new key on the account: the PIN and the face opened the old one.
    func keyChanged() {
        hasPIN = false
        biometricOn = false
        Shared.defaults.set(false, forKey: Shared.key("biometric"))
    }

    func setPIN(_ pin: String?) async {
        do {
            if let pin, try await Wipe.isCode(pin) { problem = String(spoken: "This is your erase code. Choose another PIN."); return }
            try await vault?.setPIN(pin)
        } catch { problem = describe(error) }
        hasPIN = await vault?.hasPIN ?? false
    }

    /// Only what is open counts as used: looking at the lock screen buys no time.
    private func noteUse(at time: Date) async {
        for (slot, vault) in vaults where slot != Wipe.decoy {
            if await vault.isUnlocked { Shared.noteUse(slot, at: time) }
        }
    }

    /// By the real time away, whatever has locked the vault before.
    private func signOutOverdue() async {
        for slot in Shared.toSignOut() {
            await vaults[slot]?.lock()
            do { try Shared.signOutByTime(slot) } catch { problem = describe(error) }
        }
        // AutoFill may have signed out while this app was asleep.
        let kept = Shared.slots
        let gone = profiles.map(\.slot).filter { !kept.contains($0) }
        guard !gone.isEmpty else { return }
        profiles.removeAll { gone.contains($0.slot) }
        for slot in gone { await vaults.removeValue(forKey: slot)?.lock() }
        guard gone.contains(slot) else { return }
        await AutoFillIndex.clear()
        if let next = profiles.first { await use(next) } else { await reset() }
    }

    private func closeOverdue(_ leaving: Leaving) async {
        await lockOverdue(leaving)
        await signOutOverdue()
    }

    private func lockOverdue(_ leaving: Leaving) async {
        #if os(macOS)
        let mac = true
        #else
        let mac = false
        #endif
        if leaving.locksAll(mac: mac) || inDecoy && profiles.contains(where: { leaving.locks(limit: Shared.lockSeconds($0.slot), mac: mac) }) { return await lock() }
        for (slot, vault) in vaults {
            guard leaving.locks(limit: Shared.lockSeconds(slot), mac: mac) else { continue }
            await vault.lock()
            if vault === self.vault, phase == .unlocked {
                snapshot = nil
                offersBiometric = false
                phase = .locked
            }
        }
    }

    func used() { usedAt = .now }

    /// A phone left lying open. Never sooner than 5 minutes: a half-filled form goes with the lock.
    func watchIdle() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(10))
            let idle = Date.now.timeIntervalSince(usedAt)
            guard leftAt == nil else { continue }
            await noteUse(at: usedAt)
            if idle >= 300 { await closeOverdue(.away(idle)) }
        }
    }

    /// Whoever runs the server can add an organisation and read all that is saved there.
    private func noteOrganizations() {
        guard let now = snapshot?.organizations else { return }
        let key = Shared.key("organizations")
        if let before = Shared.defaults.stringArray(forKey: key) {
            let new = now.filter { !before.contains($0.id) }
            if !new.isEmpty { joined = new.map(\.name).joined(separator: ", ") }
        }
        Shared.defaults.set(now.map(\.id), forKey: key)
    }

    /// The phone itself was locked: no key waits in memory for the time to run out.
    func phoneLocked() async { await closeOverdue(.screen) }

    /// Another program is in front on a Mac. Only "at once" locks here; the rest is up to `watchIdle`.
    func left() async {
        await noteUse(at: .now)
        await closeOverdue(.away(0))
    }

    /// iOS says that the phone is locked some seconds after the screen goes dark; asleep, the app would not hear it.
    private func stayAwake() {
        let awake = StayAwake()
        awake.begin()
        Task {
            try? await Task.sleep(for: .seconds(20))
            awake.end()
        }
    }

    func scene(_ scene: ScenePhase) async {
        switch scene {
        case .background:
            leftAt = .now
            asksOnOpen = true
            stayAwake()
            await noteUse(at: .now)
            await closeOverdue(.away(0))
        case .active:
            used()
            // Cleared even while locked: a stale time would lock again right after Face ID closes.
            defer { leftAt = nil }
            guard let leftAt else { return }
            let away = Date.now.timeIntervalSince(leftAt)
            await closeOverdue(.away(away))
            if phase == .unlocked { Task { await sync(ifChanged: true) } }
        default: break
        }
    }
}
