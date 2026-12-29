import Foundation

/// Why a merge is refused. Names of fields and ids of items may be here, values never.
public enum MergeError: Error, Equatable {
    case nothingToMerge, itemTwice, onlyLogins
    case inTrash(String), readOnly(String), passwordHidden(String)
    /// The item holds something this device cannot open or show: a merge must not take it for nothing.
    case unreadable(String)
    case unnamedField(String)
    case fieldNamedTwice(String)
    /// A value is taken from an item that is not merged.
    case foreignTake
    case slotTwice, needsName, nameTwice
    case nameTaken(String)
    case fieldGone
    /// The kept item's own value would be lost: give it a name to stay under.
    case wouldOverwrite(MergeSlot)
    /// An item is not what it was when compared: compare again.
    case changedSince
    case filesCannotMove, fileTooLarge
    /// The kept item, as read back, does not hold everything yet.
    case notConfirmed
}

/// The merge stopped after its first write was due: the kept item may be merged already, and every copy
/// but the `trashed` ones is where it was. Comparing what is left and merging again goes on from there.
public struct MergeInterrupted: Error {
    public let cause: any Error
    public let trashed: [String]
}

/// A field of a login that a merge compares. Files and passkeys are not among them: they are always kept.
public enum MergeSlot: Hashable, Sendable {
    case username, password, totp, notes
    /// As the first item that has it spells it.
    case custom(String)

    /// The same for any spelling of a custom field.
    public var key: String {
        switch self {
        case .username: "username"
        case .password: "password"
        case .totp: "totp"
        case .notes: "notes"
        case .custom(let name): "custom:" + folded(name)
        }
    }
}

private func folded(_ name: String) -> String { name.trimmed.lowercased() }

/// Which items hold a field and which of them agree on it, without the values.
public struct MergeComparison: Sendable {
    public struct Holder: Equatable, Sendable {
        public let itemID: String
        /// Items of one group hold the same value.
        public let group: Int
    }

    public struct Row: Sendable {
        public let slot: MergeSlot
        /// Not to be shown without being asked for.
        public let isSecret: Bool
        public let holders: [Holder]
    }

    public let rows: [Row]
    /// Items that have passkeys, and those that have files.
    public let passkeys: [String]
    public let attachments: [String]
    let names: [String: String]
    let revisions: [String: String]
    let order: [String]
    fileprivate let owners: [String: Owner]
    fileprivate let withUnknown: Set<String>

    /// Opens everything the items hold, and refuses items a merge is not for.
    public init(_ items: [Item]) throws {
        guard items.count > 1 else { throw MergeError.nothingToMerge }
        order = items.map(\.id)
        guard Set(order).count == items.count else { throw MergeError.itemTwice }
        let sources = try items.map { ($0.id, try $0.mergeSource()) }

        func groups(_ held: [(String, MergeField)]) -> [Holder] {
            var seen: [MergeField] = []
            return held.map { id, value in
                let group = seen.firstIndex { $0.isSame(as: value) } ?? seen.count
                if group == seen.count { seen.append(value) }
                return Holder(itemID: id, group: group)
            }
        }
        var rows: [Row] = []
        for slot in [MergeSlot.username, .password, .totp, .notes] {
            let held = sources.compactMap { id, source in source[slot].map { (id, $0) } }
            if !held.isEmpty { rows.append(Row(slot: slot, isSecret: slot != .username, holders: groups(held))) }
        }
        var seen = Set<String>()
        for field in sources.flatMap(\.1.fields) where seen.insert(folded(field.name)).inserted {
            let slot = MergeSlot.custom(field.name.trimmed)
            let held = sources.compactMap { id, source in source[slot].map { (id, $0) } }
            rows.append(Row(slot: slot, isSecret: held.contains { $0.1.kind == .hidden }, holders: groups(held)))
        }
        self.rows = rows
        passkeys = sources.filter { !$0.1.passkeys.isEmpty }.map(\.0)
        attachments = items.filter { !$0.attachments.isEmpty }.map(\.id)
        names = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.name) })
        revisions = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0.changed) })
        owners = Dictionary(uniqueKeysWithValues: items.map { ($0.id, Owner(organization: $0.organizationID, collections: Set($0.collectionIDs))) })
        withUnknown = Set(sources.filter(\.1.hasUnknown).map(\.0))
    }

    fileprivate struct Owner: Equatable, Sendable { let organization: String?, collections: Set<String> }
}

/// A merge as a person decides it. One item is kept with its name and its own values; what it lacks is taken,
/// and what the others hold differently stays with them until a person says otherwise.
public struct MergeDraft: Sendable {
    public enum Choice: Sendable {
        /// It goes to the trash with its item. A password goes to the kept item's history as well.
        case leave
        /// It takes the field's place in the kept item.
        case take
        /// It goes in beside the kept item's own, as a field with a name of its own.
        case beside
    }

    public enum State: Sendable {
        /// Everyone who holds it agrees.
        case same
        /// The kept item lacks it.
        case missing
        case differs
    }

    /// A value the kept item does not hold.
    public struct Offer: Sendable {
        public let group: Int
        public let from: String
        public let holders: [String]
        public fileprivate(set) var choice: Choice
        /// What it is called when it is kept beside.
        public fileprivate(set) var name: String
    }

    public struct Line: Identifiable, Sendable {
        public let slot: MergeSlot
        public let isSecret: Bool
        public let state: State
        public let keeperHolds: Bool
        public fileprivate(set) var offers: [Offer]
        /// Under this name the kept item's own value stays when another takes its place. Nil where nothing needs it.
        public fileprivate(set) var ownName: String?
        public var id: String { slot.key }
        fileprivate var needsOwnName: Bool { keeperHolds && slot != .password && offers.contains { $0.choice == .take } }
    }

    public let keeper: String
    public let others: [String]
    public private(set) var lines: [Line] = []
    /// More people see the kept item than saw the others, and will see what comes from them, old passwords too.
    public let sharesFurther: Bool
    /// The others whose passkeys, and whose files, move to the kept item.
    public let passkeysFrom: [String]
    public let filesFrom: [String]
    private let revisions: [String: String]
    private let ownFields: [String]
    private let unknownIn: String?

    /// `name`: how a value kept beside another is called, from its field and the item it came from.
    public init(_ comparison: MergeComparison, keeping keeper: String, name: (MergeSlot, String) -> String) {
        precondition(comparison.order.contains(keeper), "the kept item is one of the compared")
        self.keeper = keeper
        others = comparison.order.filter { $0 != keeper }
        revisions = comparison.revisions
        let owners = comparison.owners, own = owners[keeper]!
        sharesFurther = own.organization != nil && others.contains { owners[$0] != own }
        passkeysFrom = comparison.passkeys.filter { $0 != keeper }
        filesFrom = comparison.attachments.filter { $0 != keeper }
        unknownIn = others.first(where: comparison.withUnknown.contains)
        var fields: [String] = [], taken = Set<String>()
        for case .custom(let name) in comparison.rows.map(\.slot) { taken.insert(folded(name)) }
        func unused(_ slot: MergeSlot, _ item: String) -> String {
            let base = name(slot, comparison.names[item]!)
            var name = base, n = 2
            while !taken.insert(folded(name)).inserted { name = "\(base) \(n)"; n += 1 }
            return name
        }
        for row in comparison.rows {
            let mine = row.holders.first { $0.itemID == keeper }?.group
            if mine != nil, case .custom(let name) = row.slot { fields.append(name) }
            var offers: [Offer] = []
            for holder in row.holders where holder.group != mine && !offers.contains(where: { $0.group == holder.group }) {
                offers.append(Offer(group: holder.group, from: holder.itemID, holders: row.holders.filter { $0.group == holder.group }.map(\.itemID),
                                    choice: mine == nil && offers.isEmpty ? .take : .leave, name: unused(row.slot, holder.itemID)))
            }
            lines.append(Line(slot: row.slot, isSecret: row.isSecret, state: offers.isEmpty ? .same : mine == nil ? .missing : .differs, keeperHolds: mine != nil, offers: offers,
                              ownName: mine != nil && !offers.isEmpty && row.slot != .password ? unused(row.slot, keeper) : nil))
        }
        ownFields = fields
    }

    private mutating func change(_ slot: MergeSlot, _ work: (inout Line) -> Void) {
        if let at = lines.firstIndex(where: { $0.slot.key == slot.key }) { work(&lines[at]) }
    }

    /// One value only takes a field's place, so taking it leaves the one that had it.
    public mutating func choose(_ choice: Choice, for slot: MergeSlot, group: Int) {
        change(slot) { line in
            for at in line.offers.indices {
                if line.offers[at].group == group { line.offers[at].choice = choice } else if choice == .take, line.offers[at].choice == .take { line.offers[at].choice = .leave }
            }
        }
    }

    public mutating func rename(_ slot: MergeSlot, group: Int, to name: String) {
        change(slot) { line in if let at = line.offers.firstIndex(where: { $0.group == group }) { line.offers[at].name = name } }
    }

    public mutating func renameOld(_ slot: MergeSlot, to name: String) {
        change(slot) { if $0.ownName != nil { $0.ownName = name } }
    }

    /// Why it cannot go through yet, or nil.
    public var problem: MergeError? {
        if let unknownIn { return .unreadable(unknownIn) }
        do {
            try plan.check(ownFields: ownFields)
            return nil
        } catch { return error }
    }

    public var plan: MergePlan {
        MergePlan(keeper: keeper, others: others, takes: lines.flatMap { line in
            line.offers.compactMap { offer in
                switch offer.choice {
                case .leave: nil
                case .take: MergeTake(from: offer.from, slot: line.slot, place: .own(keepingOldAs: line.needsOwnName ? line.ownName : nil))
                case .beside: MergeTake(from: offer.from, slot: line.slot, place: .beside(offer.name.trimmed))
                }
            }
        }, revisions: revisions)
    }
}

public struct MergeTake: Equatable, Sendable {
    public enum Place: Equatable, Sendable {
        /// In the field's own place. What the kept item had there stays as a field of the given name; a password stays in the history.
        case own(keepingOldAs: String?)
        case beside(String)
    }

    let from: String
    let slot: MergeSlot
    let place: Place
}

/// What `Vault.merge` carries out. It names values by the items they are in and holds none.
public struct MergePlan: Sendable {
    let keeper: String
    let others: [String]
    let takes: [MergeTake]
    /// The items as they were when a person looked.
    let revisions: [String: String]

    /// `ownFields`: names of the kept item's own fields.
    func check(ownFields: [String] = []) throws(MergeError) {
        if others.isEmpty { throw .nothingToMerge }
        if Set(others + [keeper]).count != others.count + 1 { throw .itemTwice }
        var filled = Set<String>(), named = Set<String>()
        for take in takes {
            guard others.contains(take.from) else { throw .foreignTake }
            if case .own = take.place, !filled.insert(take.slot.key).inserted { throw .slotTwice }
        }
        let used = filled.union(ownFields.map { MergeSlot.custom($0).key })
        for take in takes {
            let name: String
            switch take.place {
            case .own(nil): continue
            case .own(let old?): name = old.trimmed
            case .beside(let new): name = new.trimmed
            }
            if name.isEmpty { throw .needsName }
            if used.contains(MergeSlot.custom(name).key) { throw .nameTaken(name) }
            if !named.insert(folded(name)).inserted { throw .nameTwice }
        }
    }
}

// MARK: What the items hold

/// A value and how a custom field would hold it.
struct MergeField: Sendable {
    var name: String
    let kind: CustomField.Kind
    let value: String
    /// Of a field that points at another one.
    let link: Int?

    func isSame(as other: MergeField) -> Bool {
        (kind == .linked) == (other.kind == .linked) && (kind == .linked ? link == other.link : value == other.value)
    }

    func field(named name: String) -> CustomField {
        var field = CustomField(kind: kind, name: name, value: value)
        if kind == .linked { field.raw = ["linkedId": JSON(link)] }
        return field
    }
}

/// Everything in a login, open. Making one fails on whatever is there and does not open.
struct MergeSource: Sendable {
    var username: String?, password: String?, totp: String?, notes: String?
    var fields: [MergeField] = []
    var sites: [SavedSite] = []
    /// As Bitwarden keeps them, with every value open.
    var passkeys: [JSON] = []
    var history: [(password: String, date: String)] = []
    /// There is data this app does not show and so cannot carry over.
    var hasUnknown = false

    subscript(slot: MergeSlot) -> MergeField? {
        func secret(_ value: String?) -> MergeField? { value.map { MergeField(name: "", kind: .hidden, value: $0, link: nil) } }
        return switch slot {
        case .username: username.map { MergeField(name: "", kind: .text, value: $0, link: nil) }
        case .password: secret(password)
        case .totp: secret(totp)
        case .notes: secret(notes)
        case .custom: fields.first { MergeSlot.custom($0.name).key == slot.key }
        }
    }
}

extension Item {
    /// Refuses what a merge is not for: it would need the right to change and to see every one of the items.
    func mergeSource() throws -> MergeSource {
        guard kind == .login else { throw MergeError.onlyLogins }
        if isTrashed { throw MergeError.inTrash(id) }
        guard canEdit else { throw MergeError.readOnly(id) }
        guard canViewPassword else { throw MergeError.passwordHidden(id) }
        guard let source = record.mergeSource() else { throw MergeError.unreadable(id) }
        var seen = Set<String>()
        for field in source.fields {
            if field.name.trimmed.isEmpty { throw MergeError.unnamedField(id) }
            if !seen.insert(folded(field.name)).inserted {
                throw MergeError.fieldNamedTwice(source.fields.first { folded($0.name) == folded(field.name) }!.name.trimmed)
            }
        }
        return source
    }
}

extension BitwardenRecord {
    func mergeSource() -> MergeSource? {
        struct Closed: Error {}
        func open(_ value: JSON) throws -> String? {
            if value.isNull || value == "" { return nil }
            guard let text = value.text.flatMap(key.open) else { throw Closed() }
            return text.isEmpty ? nil : text
        }
        do {
            let login = raw["login"]
            var out = MergeSource(username: try open(login["username"]), password: try open(login["password"]), totp: try open(login["totp"]), notes: try open(raw["notes"]))
            out.fields = try raw["fields"].array.map { field in
                guard let kind = field["type"].int.flatMap(CustomField.Kind.init) else { throw Closed() }
                return MergeField(name: try open(field["name"]) ?? "", kind: kind, value: kind == .linked ? "" : try open(field["value"]) ?? "", link: field["linkedId"].int)
            }
            out.sites = try login["uris"].array.compactMap { site in try open(site["uri"]).map { SavedSite($0, match: site["match"].int) } }
            out.passkeys = try login["fido2Credentials"].array.map { try Passkey.rewritten($0) { try open(.string($0)) ?? "" } }
            out.history = try raw["passwordHistory"].array.compactMap { entry in try open(entry["password"]).map { ($0, entry["lastUsedDate"].text ?? "") } }
            return out.passkeys.allSatisfy { $0["credentialId"].text != nil } && attachments.count == raw["attachments"].array.count ? out : nil
        } catch { return nil }
    }
}

extension KeywardRecord {
    func mergeSource() -> MergeSource? {
        guard let payload = payload(), case .object(let all) = payload else { return nil }
        func isUnseen(_ value: JSON) -> Bool { !value.isNull && value.plain == nil }
        let single = ["username", "password", "totp", "notes"].map { payload[$0] }, listed = payload["fields"].array
        guard !single.contains(where: isUnseen), !listed.contains(where: { isUnseen($0["value"]) }) else { return nil }
        func text(_ name: String) -> String? { payload[name].plain.flatMap { $0.isEmpty ? nil : $0 } }
        var out = MergeSource(username: text("username"), password: text("password"), totp: text("totp"), notes: text("notes"))
        out.fields = Self.fields(payload, kind: kind).map { MergeField(name: $0.name, kind: $0.kind, value: $0.value, link: nil) }
        out.sites = Self.uris(payload).map { SavedSite($0) }
        out.passkeys = payload["passkeys"].array
        out.history = passwordHistory
        out.hasUnknown = all.contains { name, value in !Self.known.contains(name) && name != "attachments" && isUnseen(value) && value != [] && value != [:] }
        return out.passkeys.allSatisfy { $0["credentialId"].text != nil } && attachments.count == payload["attachments"].array.count ? out : nil
    }
}

extension Passkey {
    /// A passkey's record with every value but the one that is never sealed opened or sealed; what this app does not know included.
    static func rewritten(_ record: JSON, _ change: (String) throws -> String) throws -> JSON {
        guard case .object(let fields) = record else { throw PasskeyError.damaged }
        return .object(Dictionary(uniqueKeysWithValues: try fields.map { name, value in
            guard name != "creationDate", let text = value.text else { return (name, value) }
            return (name, .string(try change(text)))
        }))
    }
}

/// What an edit of a stored login brings in from the ones merged into it.
struct MergedIn: Sendable {
    /// Open records.
    var passkeys: [JSON] = []
    var history: [(password: String, date: String)] = []

    /// The newest first, and all of them: the usual limit would push out what must stay.
    static func ordered(_ history: [JSON], by field: String) -> [JSON] {
        let dates: [Date] = history.map { Session.date($0[field]) ?? .distantPast }
        // By index too, so that equal dates stay in order.
        let order = history.indices.sorted { a, b in dates[a] == dates[b] ? a < b : dates[a] > dates[b] }
        return order.map { history[$0] }
    }
}

// MARK: Carrying out

/// A plan made into an edit of the kept item, from the items as they are now. It holds secrets.
struct MergeWork: Sendable {
    let draft: ItemDraft
    let isNeeded: Bool
    private let expected: MergeSource

    init(_ plan: MergePlan, in items: [Item], now: Date = .now) throws {
        func find(_ id: String) throws -> Item {
            guard let item = items.first(where: { $0.id == id }) else { throw VaultError.notFound }
            guard plan.revisions[id] == item.changed else { throw MergeError.changedSince }
            return item
        }
        try plan.check()
        let keeper = try find(plan.keeper), others = try plan.others.map(find)
        let own = try keeper.mergeSource(), sources = try others.map { try $0.mergeSource() }
        try plan.check(ownFields: own.fields.map(\.name))
        for (item, source) in zip(others, sources) where source.hasUnknown { throw MergeError.unreadable(item.id) }

        var draft = ItemDraft(editing: keeper), result = own, isNeeded = false, beside = Set<String>()
        for take in plan.takes {
            guard let value = sources[plan.others.firstIndex(of: take.from)!][take.slot] else { throw MergeError.fieldGone }
            isNeeded = true
            switch take.place {
            case .beside(let name):
                if take.slot == .password { beside.insert(value.value) }
                draft.fields.append(value.field(named: name.trimmed))
                result.fields.append(value.named(name.trimmed))
            case .own(let oldName):
                let old = own[take.slot]
                if let old {
                    if old.isSame(as: value) { continue }
                    if take.slot != .password {
                        guard let oldName = oldName?.trimmed else { throw MergeError.wouldOverwrite(take.slot) }
                        if case .custom = take.slot {} else { draft.fields.append(old.field(named: oldName)) }
                        result.fields.append(old.named(oldName))
                    }
                }
                switch take.slot {
                case .username: draft.values["username"] = value.value; result.username = value.value
                case .password: draft.values["password"] = value.value; result.password = value.value
                case .totp: draft.values["totp"] = value.value; result.totp = value.value
                case .notes: draft.notes = value.value; result.notes = value.value
                case .custom(let name):
                    let kept = old?.name ?? name
                    if let at = draft.fields.firstIndex(where: { folded($0.name) == folded(kept) }), old != nil, let oldName {
                        // The field itself moves aside, with all the server knows of it.
                        var aside = draft.fields[at]
                        aside.name = oldName.trimmed
                        draft.fields[at] = value.field(named: kept)
                        draft.fields.append(aside)
                    } else { draft.fields.append(value.field(named: kept)) }
                    result.fields.removeAll { folded($0.name) == folded(kept) }
                    result.fields.append(value.named(kept))
                }
            }
        }

        var hosts = Set(own.sites.map { folded($0.text) })
        for site in sources.flatMap(\.sites) where hosts.insert(folded(site.text)).inserted {
            draft.sites.append(site)
            result.sites.append(site)
            isNeeded = true
        }
        // What was behind the master password stays behind it.
        if !draft.reprompt, others.contains(where: \.needsReprompt) { draft.reprompt = true; isNeeded = true }

        var joined = MergedIn()
        for passkey in sources.flatMap(\.passkeys) {
            func isOne(_ other: JSON) -> Bool { other["credentialId"] == passkey["credentialId"] && other["keyValue"] == passkey["keyValue"] }
            if let at = result.passkeys.firstIndex(where: isOne) {
                // One passkey used from two copies: the site refuses a counter that went back.
                guard passkey["counter"].int ?? 0 > result.passkeys[at]["counter"].int ?? 0 else { continue }
                result.passkeys.remove(at: at)
                if let at = joined.passkeys.firstIndex(where: isOne) { joined.passkeys.remove(at: at) } else { draft.removedPasskeys.insert(passkey["credentialId"].text!) }
            }
            result.passkeys.append(passkey)
            joined.passkeys.append(passkey)
        }

        if let old = own.password, old != result.password { result.history.append((old, "")) }
        let date = now.formatted(.iso8601.year().month().day().time(includingFractionalSeconds: true))
        for entry in sources.compactMap(\.password).map({ ($0, date) }) + sources.flatMap(\.history) {
            if entry.0 == result.password || beside.contains(entry.0) || result.history.contains(where: { $0.password == entry.0 }) { continue }
            result.history.append(entry)
            joined.history.append(entry)
        }
        draft.joined = joined
        self.draft = draft
        self.isNeeded = isNeeded || !joined.passkeys.isEmpty || !joined.history.isEmpty
        expected = result
    }

    /// Whether the item, as the server gives it back, has all that is meant to be in it.
    func isHeld(by item: Item) throws -> Bool {
        let now = try item.mergeSource()
        guard now.username == expected.username, now.password == expected.password, now.totp == expected.totp, now.notes == expected.notes else { return false }
        for field in expected.fields {
            guard let held = now[.custom(field.name)], held.isSame(as: field) else { return false }
        }
        for passkey in expected.passkeys {
            guard now.passkeys.contains(where: { $0["credentialId"] == passkey["credentialId"] && $0["keyValue"] == passkey["keyValue"] }) else { return false }
        }
        let sites = Set(now.sites.map { folded($0.text) }), history = Set(now.history.map(\.password))
        guard expected.sites.allSatisfy({ sites.contains(folded($0.text)) }), expected.history.allSatisfy({ history.contains($0.password) }) else { return false }
        return item.needsReprompt || !draft.reprompt
    }
}

private extension MergeField {
    func named(_ name: String) -> MergeField { var out = self; out.name = name; return out }
}

/// How a file goes from one item to another.
struct MergeFiles: Sendable {
    let download: @Sendable (Attachment, _ itemID: String) async throws -> Data
    let upload: @Sendable (Item, _ name: String, Data) async throws -> Void
}

extension Vault {
    /// Saves the kept item with everything the plan takes, moves the files, and only when the server
    /// gives all of it back puts the others in the trash. Before the first write any error may come, and
    /// nothing has changed; an unanswered save may have been done. After it the error is `MergeInterrupted`.
    public func merge(_ plan: MergePlan) async throws {
        try await merge(plan, files: MergeFiles(download: { try await self.downloadAttachment($0, cipherID: $1) },
                                                upload: { try await self.uploadAttachment(to: $0, name: $1, plainData: $2) }))
    }

    func merge(_ plan: MergePlan, files: MergeFiles) async throws {
        try plan.check()
        try await sync(ifChanged: true)
        let work = try MergeWork(plan, in: snapshot().items)
        let moving = try plan.others.map { id in (id: id, files: try item(id).attachments) }.filter { !$0.files.isEmpty }
        if !moving.isEmpty, local { throw MergeError.filesCannotMove }
        guard moving.allSatisfy({ $0.files.allSatisfy { $0.size <= keywardAttachmentSizeLimit } }) else { throw MergeError.fileTooLarge }
        if work.isNeeded {
            // Made anew after a conflict, which then finds the item changed.
            try await write { contents, call in _ = try await contents.save(MergeWork(plan, in: contents.snapshot.items).draft, call) }
        }

        var trashed: [String] = []
        do {
            try confirm(work, plan)
            for (id, list) in moving {
                for file in list { try await move(file, of: id, to: plan.keeper, files) }
            }
            // Someone else may have written meanwhile.
            try await sync(ifChanged: true)
            try confirm(work, plan)
            for id in plan.others {
                try await write { contents, call in
                    guard let copy = contents.snapshot.items.first(where: { $0.id == id }), !copy.isTrashed else { return }
                    guard copy.changed == plan.revisions[id] else { throw MergeError.changedSince }
                    try await contents.trash(id, call)
                }
                trashed.append(id)
            }
        } catch { throw MergeInterrupted(cause: error, trashed: trashed) }
    }

    private func confirm(_ work: MergeWork, _ plan: MergePlan) throws {
        guard !isBehind, try work.isHeld(by: item(plan.keeper)) else { throw MergeError.notConfirmed }
    }

    /// A file that is there already, from a merge that stopped halfway, is not sent twice.
    private func move(_ file: Attachment, of id: String, to keeper: String, _ files: MergeFiles) async throws {
        let data = try await files.download(file, id), kept = try item(keeper)
        for same in kept.attachments where same.fileName == file.fileName {
            if try await files.download(same, keeper) == data { return }
        }
        try await files.upload(kept, file.fileName, data)
        let before = Set(kept.attachments.map(\.id))
        guard !isBehind, try item(keeper).attachments.contains(where: { !before.contains($0.id) && $0.fileName == file.fileName }) else { throw MergeError.notConfirmed }
    }
}
