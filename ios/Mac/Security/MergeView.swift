import KeywardDesk
import KeywardKit
import SwiftUI

struct MergeSeed: Identifiable { let id = UUID(); let group: [String] }

/// Copies of one login side by side: what stays, what is taken from the others, and the way of the merge itself.
struct MergeView: View {
    @Environment(AppModel.self) private var model
    @Environment(Desk.self) private var desk
    @Environment(\.dismiss) private var dismiss
    @State private var screen: MergeScreen
    /// Of guarded items nothing is shown before the password.
    @State private var confirmed = false
    @State private var asking: (() -> Void)?

    init(group: [String]) { _screen = State(initialValue: MergeScreen(group)) }

    var body: some View {
        Group {
            switch screen.phase {
            case .comparing: wait("Comparing…", nil)
            case .merging: wait("Merging…", "Do not quit keyward until it is over.")
            case .refused(let error): refused(error)
            case .choosing: choosing
            case .stopped(let error, let halfway): stopped(error, halfway)
            case .done: done
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .page().barTitle("Merge copies")
        .bar {
            if case .choosing = screen.phase {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Merge") { if screen.draft?.sharesFurther == true { guarded(merge) } else { merge() } }.disabled(!screen.canMerge) }
            } else if !screen.isMerging { ToolbarItem(placement: .cancellationAction) { Button("Close") { dismiss() } } }
        }
        .interactiveDismissDisabled(screen.isMerging)
        .asksPassword($asking) { confirmed = true }
        .task(id: isComparing) { if isComparing { await compare() } }
    }

    private var isComparing: Bool { if case .comparing = screen.phase { true } else { false } }
    private func item(_ id: String) -> Item? { model.items.first { $0.id == id } }
    private func name(_ id: String) -> String { item(id)?.name ?? "" }
    private func title(_ slot: MergeSlot) -> Text { slot.words?.text ?? Text(verbatim: slot.ownName ?? "") }

    /// How a value kept beside another is called: the field, and the item it came from.
    private static func fieldName(_ slot: MergeSlot, _ item: String) -> String { "\(slot.words?.said ?? slot.ownName ?? "") (\(item))" }

    private func guarded(_ work: @escaping () -> Void) {
        let asked = { model.secret(work) }
        if !confirmed, screen.members.contains(where: { item($0)?.needsReprompt == true }) { asking = asked } else { asked() }
    }

    // MARK: Work

    private func compare() async {
        let ids = screen.members, items = ids.compactMap { item($0) }
        guard items.count == ids.count else { return screen.compared(.failure(MergeError.changedSince), name: Self.fieldName) }
        let made = await Task.detached { Result { try MergeComparison(items) } }.value
        screen.compared(made, name: Self.fieldName)
        #if DEBUG
        if Demo.isOn, UserDefaults.standard.bool(forKey: "demoMergeGo") { merge() }
        #endif
    }

    private func merge() {
        guard let plan = screen.begin() else { return }
        Task {
            var failure: (any Error)?
            // Part of it may be done before a refusal, so what the vault holds is shown either way.
            do { try await model.write { vault in do { try await vault.merge(plan) } catch { failure = error } } } catch { failure = failure ?? error }
            screen.finished(failure)
            if case .done = screen.phase { desk.item = screen.keeper }
        }
    }

    private func again() {
        Task {
            await model.sync()
            screen.again()
        }
    }

    // MARK: The states

    private func wait(_ title: LocalizedStringKey, _ words: LocalizedStringKey?) -> some View {
        VStack(spacing: 12) {
            ProgressView().tint(Theme.accent)
            Text(title).font(.kwSub.weight(.semibold))
            if let words { Text(words).font(.kwSecond).foregroundStyle(Theme.dim) }
        }
        .accessibilityElement(children: .combine)
    }

    private func say(_ error: any Error) -> Text { (error as? MergeError)?.words(name).text ?? Text(verbatim: describe(error)) }

    private func refused(_ error: any Error) -> some View {
        plain(.nothing, "These items cannot be merged", [say(error)]) {
            if let id = screen.culprit(error) { Button { screen.leaveOut(id) } label: { Text("Merge without “\(name(id))”") }.glassButton() }
            PrimaryButton(title: "Compare once more", action: again)
        }
    }

    private func stopped(_ error: any Error, _ halfway: Bool) -> some View {
        plain(.nothing, halfway ? "The merge has stopped halfway" : "The merge has stopped",
              [say(error)] + (halfway ? [Text("Nothing is lost: the kept item may hold everything already, and what was not confirmed is not in the trash. Compare once more to go on.")] : [])) {
            PrimaryButton(title: "Compare once more", action: again)
        }
    }

    private var done: some View {
        plain(.empty, "The copies are merged", [Text("The others are in the trash.")]) { PrimaryButton(title: "Done") { dismiss() } }
    }

    private func plain(_ scene: BrandScene.Name, _ title: LocalizedStringKey, _ words: [Text], @ViewBuilder _ actions: () -> some View) -> some View {
        VStack(spacing: 14) {
            BrandScene(name: scene)
            Text(title).font(.kwLead.weight(.bold)).accessibilityAddTraits(.isHeader)
            ForEach(words.indices, id: \.self) { words[$0].foregroundStyle(Theme.dim).fixedSize(horizontal: false, vertical: true) }
            VStack(spacing: 8) { actions() }.frame(maxWidth: 300).padding(.top, 6)
        }
        .multilineTextAlignment(.center).padding(24).frame(maxWidth: 460)
    }

    // MARK: The choice

    @ViewBuilder private var choosing: some View {
        if let draft = screen.draft {
            let same = draft.lines.filter { $0.offers.isEmpty }, open = draft.lines.filter { !$0.offers.isEmpty }
            Panels {
                if let failure = screen.failure { Section { FailureCard(failure: Failure(failure)).bare() } }
                Section { ForEach(screen.members, id: \.self) { member($0) } } header: { Text("Kept item") } footer: {
                    Text("The others go to the trash once the server has confirmed that this one holds all that was chosen. What is not taken stays only in the trash.")
                }
                ForEach(open) { line in
                    Section { MergeLineRows(line: line, keeper: draft.keeper, item: item, guarded: guarded) { work in screen.change(work) } } header: { title(line.slot) } footer: {
                        if line.slot == .password { Text("A password that is not taken stays in the history of the kept item.") }
                    }
                }
                if !same.isEmpty {
                    Section {
                        LabeledContent { same.dropFirst().reduce(same.first.map { title($0.slot) } ?? Text(verbatim: "")) { Text("\($0), \(title($1.slot))") } } label: { Text("The same in all") }
                    }
                }
                if draft.sharesFurther || !draft.passkeysFrom.isEmpty || !draft.filesFrom.isEmpty {
                    Section {
                        if draft.sharesFurther {
                            Label("More people see the kept item than saw the others. They will see what comes from them too, old passwords included.", image: "exclamationmark.shield.fill").foregroundStyle(Theme.rose)
                        }
                        if !draft.passkeysFrom.isEmpty { Label("Passkeys move from: \(draft.passkeysFrom.map(name).joined(separator: ", "))", image: "person.badge.key") }
                        if !draft.filesFrom.isEmpty { Label("Files move from: \(draft.filesFrom.map(name).joined(separator: ", "))", image: "paperclip") }
                    }
                }
            }
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if let problem = screen.problem {
                    HStack(spacing: 8) {
                        Image(decorative: "exclamationmark.circle.fill")
                        problem.words(name).text.fixedSize(horizontal: false, vertical: true)
                    }
                    .foregroundStyle(Theme.rose).padding(.horizontal, 16).padding(.vertical, 10).background(Theme.wrong, in: .capsule).padding(12)
                }
            }
        }
    }

    @ViewBuilder private func member(_ id: String) -> some View {
        if let item = item(id) {
            let kept = screen.keeper == id
            HStack(spacing: 10) {
                Button { screen.keep(id, name: Self.fieldName) } label: {
                    HStack(spacing: 12) {
                        ItemIcon(item: item)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(verbatim: item.name).fontWeight(.medium).lineLimit(1)
                            Text(verbatim: [item.subtitle, model.owner(item), item.changed.isEmpty ? "" : item.changed.day].filter { !$0.isEmpty }.joined(separator: " · ")).font(.kwSmall).foregroundStyle(Theme.dim).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                        if kept { Image(decorative: "checkmark").foregroundStyle(Theme.accent) }
                    }
                }
                .accessibilityHint(Text("Keep this one")).accessibilityAddTraits(kept ? .isSelected : [])
                if screen.members.count > 2 {
                    Button { screen.leaveOut(id) } label: { Image("xmark").foregroundStyle(Theme.dim).frame(width: 32, height: 32).hovers(in: .circle) }
                        .buttonStyle(Press()).help(Text("Leave out")).accessibilityLabel(Text("Leave out"))
                }
            }
        }
    }
}

/// One field: what the kept item has in it, and what each of the others offers.
private struct MergeLineRows: View {
    let line: MergeDraft.Line
    let keeper: String
    let item: (String) -> Item?
    let guarded: (@escaping () -> Void) -> Void
    let change: ((inout MergeDraft) -> Void) -> Void

    var body: some View {
        if line.keeperHolds {
            VStack(alignment: .leading, spacing: 8) {
                MergeValue(caption: Text("In the kept item"), value: item(keeper)?.value(line.slot) ?? "", secret: line.isSecret, guarded: guarded).id(keeper)
                if let own = line.ownName, line.offers.contains(where: { $0.choice == .take }) {
                    KeptName(title: "Name for the old value", text: Binding { own } set: { name in change { $0.renameOld(line.slot, to: name) } })
                }
            }
        } else { Text("Not in the kept item").font(.kwSecond).foregroundStyle(Theme.dim) }
        ForEach(line.offers, id: \.group) { offer in
            VStack(alignment: .leading, spacing: 8) {
                MergeValue(caption: caption(offer), value: item(offer.from)?.value(line.slot) ?? "", secret: line.isSecret, guarded: guarded).id(offer.from)
                Segments("What to do with it", selection: Binding { offer.choice } set: { choice in change { $0.choose(choice, for: line.slot, group: offer.group) } }) {
                    Text("Do not take").tag(MergeDraft.Choice.leave)
                    Text(line.keeperHolds ? "Replace" : "Take").tag(MergeDraft.Choice.take)
                    if line.keeperHolds || line.offers.count > 1 { Text("Keep both").tag(MergeDraft.Choice.beside) }
                }
                if offer.choice == .beside {
                    KeptName(title: "Name of the added field", text: Binding { offer.name } set: { name in change { $0.rename(line.slot, group: offer.group, to: name) } })
                }
            }
            .padding(.vertical, 4)
        }
    }

    private func caption(_ offer: MergeDraft.Offer) -> Text {
        let name = item(offer.from)?.name ?? ""
        return offer.holders.count > 1 ? Text("From “\(name)” and \(String(offer.holders.count - 1)) more") : Text("From “\(name)”")
    }
}

private struct KeptName: View {
    let title: LocalizedStringKey
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.kwSmall).foregroundStyle(Theme.dim)
            TextField("", text: $text).focused($focused).accessibilityLabel(Text(title))
                .padding(.horizontal, 12).frame(height: 32).background(focused ? Theme.text.opacity(0.12) : Theme.fill, in: .capsule).contentShape(.capsule).onTapGesture { focused = true }
        }
    }
}

/// A secret is covered until the eye is pressed. Nothing here copies.
private struct MergeValue: View {
    let caption: Text
    let value: String
    let secret: Bool
    let guarded: (@escaping () -> Void) -> Void
    @State private var shown = false

    var body: some View {
        HStack(spacing: 8) {
            VStack(alignment: .leading, spacing: 1) {
                caption.font(.kwSmall).foregroundStyle(Theme.dim)
                Group {
                    if !secret { Text(verbatim: value) } else if shown { Text(secret: value) } else { Text(verbatim: "••••••••••") }
                }
                .font(secret ? .kwMono : .kwBody).lineLimit(4).privacySensitive(secret)
            }
            Spacer(minLength: 0)
            if secret {
                Button { if shown { shown = false } else { guarded { shown = true } } } label: {
                    Image(decorative: shown ? "eye.slash" : "eye").foregroundStyle(Theme.dim).frame(width: 32, height: 32).hovers(in: .circle).contentShape(.circle)
                }
                .buttonStyle(Press()).accessibilityLabel(Text(shown ? "Hide" : "Show"))
            }
        }
    }
}
