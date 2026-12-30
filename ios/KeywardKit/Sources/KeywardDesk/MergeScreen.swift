#if os(macOS)
import KeywardKit

/// The merge screen from the comparison to the end. The app compares, shows and calls `Vault.merge`.
public struct MergeScreen: Sendable {
    public enum Phase: Sendable {
        case comparing
        /// These items cannot be merged as they are.
        case refused(any Error)
        case choosing
        case merging
        /// Only a new comparison leads on. `halfway`: the kept item may hold everything already.
        case stopped(any Error, halfway: Bool)
        case done
    }

    public private(set) var phase = Phase.comparing
    /// What is merged, the opened item first.
    public private(set) var members: [String]
    public private(set) var keeper: String
    public private(set) var draft: MergeDraft?
    /// Nothing was changed by the try that failed so.
    public private(set) var failure: (any Error)?
    private var comparison: MergeComparison?

    /// `group`: `VaultHealth.mergeGroup`.
    public init(_ group: [String]) { (members, keeper) = (group, group[0]) }

    public var isMerging: Bool { if case .merging = phase { true } else { false } }
    private var isChoosing: Bool { if case .choosing = phase { true } else { false } }
    public var problem: MergeError? { draft?.problem }
    public var canMerge: Bool { isChoosing && draft != nil && problem == nil }

    /// Which item a refusal is about, if the merge can do without it.
    public func culprit(_ error: any Error) -> String? {
        guard members.count > 2 else { return nil }
        return switch error as? MergeError {
        case .inTrash(let id), .readOnly(let id), .passwordHidden(let id), .unreadable(let id), .unnamedField(let id): members.contains(id) ? id : nil
        default: nil
        }
    }

    public mutating func compared(_ result: Result<MergeComparison, any Error>, name: (MergeSlot, String) -> String) {
        guard case .comparing = phase else { return }
        switch result {
        case .success(let made):
            comparison = made
            draft = MergeDraft(made, keeping: keeper, name: name)
            phase = .choosing
        case .failure(let error): phase = .refused(error)
        }
    }

    /// Another kept item is another question: the choices begin anew.
    public mutating func keep(_ id: String, name: (MergeSlot, String) -> String) {
        guard isChoosing, let comparison, id != keeper, members.contains(id) else { return }
        keeper = id
        failure = nil
        draft = MergeDraft(comparison, keeping: id, name: name)
    }

    /// It is not a copy after all, or it is what the merge was refused for.
    public mutating func leaveOut(_ id: String) {
        guard !isMerging, members.count > 2, members.contains(id) else { return }
        members.removeAll { $0 == id }
        if keeper == id { keeper = members[0] }
        again()
    }

    public mutating func change(_ work: (inout MergeDraft) -> Void) {
        guard isChoosing, draft != nil else { return }
        work(&draft!)
    }

    /// The plan to carry out, or nil while something stands in its way.
    public mutating func begin() -> MergePlan? {
        guard canMerge, let draft else { return nil }
        failure = nil
        phase = .merging
        return draft.plan
    }

    public mutating func finished(_ error: (any Error)?) {
        guard isMerging else { return }
        switch error {
        case nil: phase = .done
        case let stop as MergeInterrupted:
            members.removeAll { stop.trashed.contains($0) }
            phase = members.count < 2 ? .done : .stopped(stop.cause, halfway: true)
        case let error? where error as? MergeError == .changedSince || error as? VaultError == .notFound: phase = .stopped(error, halfway: false)
        case let error?: (phase, failure) = (.choosing, error)
        }
    }

    public mutating func again() {
        guard !isMerging else { return }
        (phase, draft, comparison, failure) = (.comparing, nil, nil, nil)
    }
}

extension MergeSlot {
    /// Nil for a field of the item's own, which has its own name.
    public var words: Words? {
        switch self {
        case .username: Words("Username")
        case .password: Words("Password")
        case .totp: Words("One-time code secret")
        case .notes: Words("Notes")
        case .custom: nil
        }
    }

    public var ownName: String? { if case .custom(let name) = self { name } else { nil } }
}

extension Item {
    /// What the item has in a field of the comparison. A secret: shown only when asked for.
    public func value(_ slot: MergeSlot) -> String? {
        switch slot {
        case .username: value("username")
        case .password: value("password")
        case .totp: value("totp")
        case .notes: notes
        case .custom: fields.first { MergeSlot.custom($0.name).key == slot.key }?.value
        }
    }
}

extension MergeError {
    /// `name` of an item by its id.
    public func words(_ name: (String) -> String) -> Words {
        switch self {
        case .nothingToMerge, .itemTwice: Words("There is nothing to merge.")
        case .onlyLogins: Words("Only logins can be merged.")
        case .inTrash(let id): Words("“%@” is in the trash.", name(id))
        case .readOnly(let id): Words("You may not change “%@”.", name(id))
        case .passwordHidden(let id): Words("The password of “%@” is hidden from you.", name(id))
        case .unreadable(let id): Words("“%@” holds something this app cannot carry over.", name(id))
        case .unnamedField(let id): Words("“%@” has a field without a name. Give it one first.", name(id))
        case .fieldNamedTwice(let field): Words("One item has two fields named “%@”. Rename one of them first.", field)
        case .foreignTake, .slotTwice, .fieldGone, .changedSince: Words("An item was changed meanwhile. Compare once more.")
        case .needsName: Words("Give the kept field a name.")
        case .nameTwice: Words("Two kept fields have one name.")
        case .nameTaken(let field): Words("There is a field named “%@” already.", field)
        case .wouldOverwrite: Words("The old value needs a name to stay under.")
        case .filesCannotMove: Words("Files cannot be moved in this vault.")
        case .fileTooLarge: Words("One of the files is too large to be moved.")
        case .notConfirmed: Words("The server has not confirmed yet that the kept item holds everything.")
        }
    }
}
#endif
