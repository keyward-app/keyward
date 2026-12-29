import KeywardKit
import SwiftUI

extension Optional where Wrapped == Access {
    var title: LocalizedStringKey {
        switch self {
        case nil: "No access"
        case .read: "Can view"
        case .write: "Can edit"
        }
    }
}

extension OrganizationRole {
    var title: LocalizedStringKey {
        switch self {
        case .owner: "Owner"
        case .admin: "Administrator"
        case .member: "Member"
        }
    }
}

/// What two people compare. In groups, to be read aloud; words stay as Bitwarden writes them.
struct CodeRow: View {
    let title: LocalizedStringKey
    let code: String

    var body: some View {
        let isHex = code.allSatisfy(\.isHexDigit), groups = isHex ? stride(from: 0, to: code.count, by: 4).map { String(code.dropFirst($0).prefix(4)) } : [code]
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.kwSmall).foregroundStyle(.secondary)
            Text(verbatim: groups.joined(separator: " ")).font(.kwMono).textSelection(.enabled)
        }
        .accessibilityElement(children: .combine)
    }
}

/// One line per collection of the organization, with what a person may do there.
private struct AccessRows: View {
    let collections: [Snapshot.Named]
    let access: (String) -> Access?
    let change: (String, Access?) -> Void

    var body: some View {
        ForEach(collections) { collection in
            Picker(selection: Binding { access(collection.id) } set: { change(collection.id, $0) }) {
                ForEach([nil, .read, .write] as [Access?], id: \.self) { Text($0.title).tag($0) }
            } label: { Text(verbatim: collection.name) }
        }
    }
}

/// What is in an organization, and who.
struct OrganizationView: View {
    let id: String
    @Binding var deleting: Snapshot.Named?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var sharing: Sharing?
    @State private var failure: Failure?
    @State private var busy = false
    @State private var stale = false
    @State private var inviting = false
    @State private var admitting: Member?
    @State private var leaving = false
    @State private var naming: CollectionNaming?
    @State private var dropping: Snapshot.Named?
    @State private var erasing: Snapshot.Named?

    private var collections: [Snapshot.Named] { model.snapshot?.collections.filter { $0.organizationID == id } ?? [] }
    private var byEmail: Bool { model.vault?.invitations == .email }

    var body: some View {
        let organization = model.snapshot?.organizations.first { $0.id == id }
        Panels {
            if let organization {
                Section {
                    VStack(spacing: 8) {
                        Monogram(name: organization.name, size: 96, main: true)
                        Text(verbatim: organization.name).font(.kwSub.weight(.semibold)).multilineTextAlignment(.center)
                        if organization.isOwned { Text("You are the owner").font(.kwSecond).foregroundStyle(.secondary) }
                    }
                    .frame(maxWidth: .infinity).bare()
                }
                if let failure {
                    Section { FailureCard(failure: failure).bare() }
                }
                Section {
                    ContentCount(organization: organization)
                    MoveItemsLink(organization: organization)
                }
                if !collections.isEmpty || organization.makesCollections { shelves(organization) }
                if !model.decoyIsOpen { people(organization) }
                Section {
                    if organization.isOwned {
                        Button(role: .destructive) { deleting = organization } label: { Label("Delete the organization", image: "trash").foregroundStyle(Theme.rose) }.disabled(busy)
                    }
                    if let me = sharing?.me, me.role != .owner {
                        Button(role: .destructive) { leaving = true } label: { Label("Leave the organization", image: "rectangle.portrait.and.arrow.right").foregroundStyle(Theme.rose) }.disabled(busy)
                    }
                } footer: { if !organization.isOwned { Text("Only its owner can delete it.") } }
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Organization").navigationBarTitleDisplayMode(.inline)
        .refreshable { await model.sync() }
        .task(id: model.syncedAt) { await load() }
        .onChange(of: organization == nil) { _, gone in if gone { dismiss() } }
        .sheet(isPresented: $inviting, onDismiss: { Task { await load() } }) { InviteView(organizationID: id, collections: collections) }
        .sheet(item: $admitting, onDismiss: { Task { await load() } }) { AdmitView(organizationID: id, member: $0, collections: collections) }
        .sheet(item: $naming) { NameCollection(organizationID: id, collection: $0.collection) }
        .alert("Delete this collection?", isPresented: Binding { dropping != nil } set: { if !$0 { dropping = nil } }, presenting: dropping) { collection in
            Button("Delete", role: .destructive) { run { try await $0.deleteCollection(collection.id, in: id) } }
            Button("Cancel", role: .cancel) {}
        } message: { collection in
            let inside = model.snapshot?.items.filter { $0.collectionIDs.contains(collection.id) } ?? []
            Text("“\(collection.name)” goes, its items stay in the organization. Those in no other collection, \(inside.count { $0.collectionIDs.count == 1 }), are then seen only by the owner and administrators.")
        }
        .sheet(item: $erasing, onDismiss: { Task { await load() } }) { EraseCollection(organizationID: id, collection: $0) }
        .confirmationDialog("Leave the organization?", isPresented: $leaving, titleVisibility: .visible) {
            if let me = sharing?.me { Button("Leave", role: .destructive) { run { try await $0.remove(me, from: id) } } }
        } message: { Text("Its items disappear from your devices. Only a new invitation brings you back.") }
    }

    private func shelves(_ organization: Snapshot.Named) -> some View {
        Section {
            ForEach(collections) { collection in
                // Keyward's own server keeps the last collection of an organization.
                let deletable = collection.isDeletable && (byEmail || collections.count > 1)
                HStack {
                    Label { Text(verbatim: collection.name).lineLimit(1).truncationMode(.middle) } icon: { Image(decorative: "folder") }
                    Spacer()
                    if collection.isRenamable || deletable {
                        Menu { actions(collection, deletable: deletable) } label: { Image("ellipsis") }
                            .menuIndicator(.hidden).fixedSize().foregroundStyle(.secondary).accessibilityLabel(Text("More")).disabled(busy)
                    }
                }
                .contextMenu { actions(collection, deletable: deletable) }
            }
            if organization.makesCollections { Button { naming = CollectionNaming() } label: { Label("New collection", image: "folder.badge.plus") }.disabled(busy) }
        } header: { Text("Collections") }
    }

    @ViewBuilder private func actions(_ collection: Snapshot.Named, deletable: Bool) -> some View {
        if collection.isRenamable { Button("Rename", image: .pencil) { naming = CollectionNaming(collection: collection) } }
        if deletable { Button("Delete", image: .trash, role: .destructive) { if byEmail { dropping = collection } else { erasing = collection } } }
    }

    /// Members, invitations and those who wait.
    @ViewBuilder private func people(_ organization: Snapshot.Named) -> some View {
        if !byEmail, collections.isEmpty, let me = sharing?.me {
            Section { CodeRow(title: "Your code", code: me.code) } header: { Text("You are waiting for access") } footer: {
                Text("Whoever invited you opens this organization and lets you in. Tell them this code by voice or in person.")
            }
        }
        if stale {
            Section {
                Button { run { try await $0.renewKeys(in: organization.id) } } label: {
                    HStack { Label("Finish changing the keys", image: "key.radiowaves.forward"); if busy { Spacer(); ProgressView() } }
                }
                .disabled(busy)
            } footer: { Text("Someone lost access and may still know the old keys.") }
        }
        if let waiting = sharing?.members.filter(\.isWaiting), !waiting.isEmpty {
            Section("Waiting for access") {
                ForEach(waiting) { member in
                    Button { admitting = member } label: { row(member, note: "Compare the codes and let in") }.tint(.primary).disabled(busy)
                }
            }
        }
        Section {
            if let sharing {
                ForEach(sharing.members.filter { !byEmail || !$0.isWaiting }) { member in
                    NavigationLink { MemberView(organization: organization, member: member, me: sharing.me, collections: collections) } label: { row(member, note: member.isSuspended ? "Suspended" : member.role.title) }
                }
            } else if failure == nil { HStack { Spacer(); ProgressView(); Spacer() } }
            if organization.isManaged, !collections.isEmpty {
                Button { inviting = true } label: { Label("Invite", image: "person.badge.plus") }.disabled(busy)
            }
        } header: { Text("Members") } footer: { if byEmail, !organization.isManaged { Text("This server shows the other members to administrators only.") } }
        if let invitations = sharing?.invitations, !invitations.isEmpty {
            Section {
                ForEach(invitations) { invitation in
                    VStack(alignment: .leading, spacing: 2) {
                        if let email = invitation.email { Text(verbatim: email).lineLimit(1).truncationMode(.middle); Text(invitation.role.title).font(.kwSmall).foregroundStyle(.secondary) } else { Text(invitation.role.title) }
                        if let expires = invitation.expires { Text("Works until \(expires.formatted(.dateTime.day().month().hour().minute().locale(Language.current.locale)))").font(.kwSmall).foregroundStyle(.secondary) }
                    }
                    .rowActions(allowsFullSwipe: false) {
                        Button("Cancel the invitation", image: .xmark) { run { try await $0.cancel(invitation: invitation.id, in: id) } }.tint(Theme.danger)
                    }
                    .contextMenu { Button("Cancel the invitation", image: .xmark, role: .destructive) { run { try await $0.cancel(invitation: invitation.id, in: id) } } }
                }
            } header: { Text("Unused invitations") }
        }
    }

    private func row(_ member: Member, note: LocalizedStringKey) -> some View {
        HStack(spacing: 12) {
            Monogram(name: member.email, size: 36)
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(verbatim: member.email).lineLimit(1).truncationMode(.middle)
                    if member.isMe { Text("you").font(.kwSmall).foregroundStyle(.secondary) }
                }
                Text(member.isChanged ? "The keys were replaced" : note).font(.kwSmall).foregroundStyle(member.isChanged ? Theme.rose : .secondary)
            }
        }
    }

    private func load() async {
        guard let vault = model.vault, !model.decoyIsOpen, model.snapshot?.organizations.contains(where: { $0.id == id }) == true else { return }
        do {
            sharing = try await vault.sharing(of: id)
            stale = try await vault.needsNewKeys(in: id)
            failure = nil
        } catch { if !Task.isCancelled { failure = Failure(error) } }
    }

    private func run(_ work: @escaping (Vault) async throws -> Void) {
        busy = true; failure = nil
        Task {
            do { try await model.write(work); await load() } catch { let refused = Failure(error); await load(); failure = refused }
            busy = false
        }
    }
}

/// On keyward's own server the items go with their collection, so they are counted as the server has them now.
struct EraseCollection: View {
    let organizationID: String
    let collection: Snapshot.Named
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var count: Int?
    @State private var failure: Failure?

    var body: some View {
        if let count {
            ErasingView(title: "Delete the collection", text: "“\(collection.name)” is deleted for everyone with all its items, \(count), past the trash. Items that do not open here and those added in the meantime go too. This cannot be undone: move out first what is still needed.") { password in
                guard let vault = model.vault else { throw VaultError.locked }
                try await vault.check(password: password)
                try await model.write(in: vault) { try await $0.deleteCollection(collection.id, in: organizationID) }
            }
        } else {
            NavigationStack {
                Panels {
                    Section {
                        if let failure { FailureCard(failure: failure).bare() } else { HStack { Spacer(); ProgressView(); Spacer() }.bare() }
                    }
                }
                .page().spokenTitle("Delete the collection").navigationBarTitleDisplayMode(.inline)
                .bar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
            }
            .task { await look() }
        }
    }

    private func look() async {
        do {
            try await model.write { try await $0.sync() }
            guard let snapshot = model.snapshot, snapshot.collections.contains(where: { $0.id == collection.id }) else { return dismiss() }
            count = snapshot.items.count { $0.collectionIDs.contains(collection.id) }
        } catch { if !Task.isCancelled { failure = Failure(error) } }
    }
}

struct CollectionNaming: Identifiable {
    /// Nil for a new one.
    var collection: Snapshot.Named?
    var id: String { collection?.id ?? "" }
}

struct NameCollection: View {
    let organizationID: String
    let collection: Snapshot.Named?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0
    @FocusState private var typing: Bool

    private var typed: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Panels {
                Section {
                    TextField("Name", text: $name).focused($typing).submitLabel(.done).onSubmit { save() }.disabled(busy)
                } footer: {
                    if collection == nil, model.vault?.invitations == .link { Text("At first only you have access. Give it to others in the list of members.") }
                    else if collection == nil { Text("At first only you and those who run the organization have access. Give it to others in the list of members.") }
                }
                if let failure {
                    Section { FailureCard(failure: failure).bare() }
                }
                Section {
                    PrimaryButton(title: collection == nil ? "Create" : "Save", busy: busy, action: save).bare().disabled(typed.isEmpty || typed == collection?.name)
                }
            }
            .listSectionSpacing(.compact)
            .page().spokenTitle(collection == nil ? "New collection" : "Rename the collection").navigationBarTitleDisplayMode(.inline).refused(refusal)
            .bar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) } }
            .onAppear { name = collection?.name ?? ""; typing = true }
        }
        .interactiveDismissDisabled(busy)
    }

    private func save() {
        guard !typed.isEmpty, typed != collection?.name, !busy else { return }
        busy = true; failure = nil
        Task {
            do {
                try await model.write {
                    if let collection { try await $0.renameCollection(collection.id, to: typed, in: organizationID) } else { try await $0.createCollection(typed, in: organizationID) }
                }
                dismiss()
            } catch { failure = Failure(error); refusal += 1 }
            busy = false
        }
    }
}

private struct MemberView: View {
    let organization: Snapshot.Named
    @State var member: Member
    let me: Member?
    let collections: [Snapshot.Named]
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var failure: Failure?
    @State private var removing = false
    @State private var handing = false

    /// An administrator manages everyone but the owner.
    private var byEmail: Bool { model.vault?.invitations == .email }
    private var managed: Bool { !member.isMe && member.role != .owner && me.map { $0.role != .member } == true }

    var body: some View {
        // Read so that a role or an access that was not confirmed goes back to what it is.
        let _ = model.coversSecrets
        Panels {
            Section {
                VStack(spacing: 8) {
                    Monogram(name: member.email, size: 96, main: true)
                    Text(verbatim: member.email).font(.kwSub.weight(.semibold)).multilineTextAlignment(.center)
                    Text(member.role.title).font(.kwSecond).foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity).bare()
            }
            if member.isChanged {
                Section { FailureCard(failure: Failure(SharingError.changedKeys(member.email))).bare() }
            }
            if let failure {
                Section { FailureCard(failure: failure).bare() }
            }
            if !member.code.isEmpty {
                Section { CodeRow(title: member.isMe ? "Your code" : "Code", code: member.code) } footer: {
                    if !member.isMe { Text("It must be the same as on their screen.") }
                }
            }
            if managed {
                Section {
                    Picker("Role", selection: Binding { member.role } set: { role in giving(role == .admin) { try await $0.setRole(role, of: member, in: organization.id) } }) {
                        ForEach([OrganizationRole.admin, .member], id: \.self) { Text($0.title).tag($0) }
                    }
                } footer: { Text("Administrators invite and remove people.") }
                if byEmail, member.role != .member {
                    Section {} footer: { Text("Administrators of this server see every collection.") }
                } else {
                    Section("Collections") {
                        AccessRows(collections: collections) { member.access[$0] } change: { collection, access in
                            // Every access given here comes with the passwords, which another client may have hidden from the member.
                            giving(access != nil) { try await $0.setAccess(access, in: collection, of: member, organizationID: organization.id) }
                        }
                    }
                }
            }
            if !byEmail, !member.isMe, me?.role == .owner {
                Section {
                    Button("Make the owner", image: .crown) { handing = true }
                } footer: { Text("You stay as an administrator.") }
                .confirmationDialog("Hand the organization over?", isPresented: $handing, titleVisibility: .visible) {
                    Button("Hand over") { model.secret { run(leaves: true) { try await $0.handOver(organization.id, to: member) } } }
                } message: { Text("Only \(member.email) will be able to delete the organization or give it back.") }
            }
            if managed {
                Section {
                    Button(role: .destructive) { removing = true } label: { Label("Remove from the organization", image: "person.badge.minus").foregroundStyle(Theme.rose) }
                }
                .confirmationDialog("Remove \(member.email)?", isPresented: $removing, titleVisibility: .visible) {
                    Button("Remove", role: .destructive) { run(leaves: true) { try await $0.remove(member, from: organization.id) } }
                } message: { Text(byEmail ? "What was already seen or copied stays known: change those passwords." : "The keys of the collections change at once. What was already seen or copied stays known: change those passwords.") }
            }
        }
        .listSectionSpacing(.compact).disabled(busy)
        .overlay { if busy { ProgressView().controlSize(.large) } }
        .page().spokenTitle("Member").navigationBarTitleDisplayMode(.inline).navigationBarBackButtonHidden(busy)
    }

    /// Whoever is let in reads the secrets on a screen of their own.
    private func giving(_ opens: Bool, _ work: @escaping (Vault) async throws -> Void) {
        if opens { model.secret { run(work) } } else { run(work) }
    }

    private func run(leaves: Bool = false, _ work: @escaping (Vault) async throws -> Void) {
        busy = true; failure = nil
        Task {
            do { try await model.write(work); if leaves { dismiss() } } catch { failure = Failure(error) }
            if let now = try? await model.vault?.sharing(of: organization.id).members.first(where: { $0.id == member.id }) { member = now }
            busy = false
        }
    }
}

/// The keys go to whoever holds this code, so it is compared before.
private struct AdmitView: View {
    let organizationID: String
    let member: Member
    let collections: [Snapshot.Named]
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0

    var body: some View {
        NavigationStack {
            Panels {
                Section {
                    VStack(spacing: 8) {
                        Monogram(name: member.email, size: 96, main: true)
                        Text(verbatim: member.email).font(.kwSub.weight(.semibold)).multilineTextAlignment(.center)
                    }
                    .frame(maxWidth: .infinity).bare()
                }
                Section { CodeRow(title: "Code", code: member.code) } footer: {
                    Text(model.vault?.invitations == .email
                        ? "Call them or meet: the settings of their account show the same words, in keyward as “Your code”, in Bitwarden as the fingerprint phrase. If they differ, someone stands between you."
                        : "Call them or meet: the page of the organization on their screen shows the same code. If it differs, someone stands between you.")
                }
                if !member.waiting.isEmpty {
                    Section("Collections") {
                        ForEach(collections.filter { member.waiting[$0.id] != nil }) { collection in
                            LabeledContent { Text(member.waiting[collection.id].title) } label: { Text(verbatim: collection.name) }
                        }
                    }
                }
                if let failure {
                    Section { FailureCard(failure: failure).bare() }
                }
                Section {
                    PrimaryButton(title: "The codes match, let in", icon: "checkmark", busy: busy) { model.secret(admit) }.bare()
                }
            }
            .listSectionSpacing(.compact)
            .page().spokenTitle("Waiting for access").navigationBarTitleDisplayMode(.inline).refused(refusal)
            .bar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) } }
        }
        .interactiveDismissDisabled(busy)
    }

    private func admit() {
        guard !busy else { return }
        busy = true; failure = nil
        Task {
            do { try await model.write { try await $0.admit(member, in: organizationID) }; dismiss() } catch { failure = Failure(error); refusal += 1 }
            busy = false
        }
    }
}

private struct InviteView: View {
    let organizationID: String
    let collections: [Snapshot.Named]
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var role = OrganizationRole.member
    @State private var access: [String: Access] = [:]
    @State private var lifetime: TimeInterval = 86_400
    @State private var email = ""
    @State private var made: Invitation?
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0

    var body: some View {
        NavigationStack {
            Panels {
                if let made { result(made) } else { form }
            }
            .listSectionSpacing(.compact)
            .page().spokenTitle("Invitation").navigationBarTitleDisplayMode(.inline).refused(refusal)
            .bar {
                if made == nil { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) } }
                else { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            }
        }
        .interactiveDismissDisabled(busy || made != nil)
        .onAppear { if access.isEmpty { access = Dictionary(uniqueKeysWithValues: collections.map { ($0.id, .read) }) } }
    }

    private var byEmail: Bool { model.vault?.invitations == .email }

    @ViewBuilder private var form: some View {
        Section {
            if byEmail { TextField("Email", text: $email).keyboardType(.emailAddress).textContentType(.emailAddress).textInputAutocapitalization(.never).autocorrectionDisabled() }
            Picker("Role", selection: $role) { ForEach([OrganizationRole.member, .admin], id: \.self) { Text($0.title).tag($0) } }
            if !byEmail {
                Picker("Works for", selection: $lifetime) {
                    ForEach([3600, 86_400, 604_800] as [TimeInterval], id: \.self) {
                        Text(verbatim: Duration.seconds($0).formatted(.units(allowed: [.days, .hours], width: .wide).locale(Language.current.locale))).tag($0)
                    }
                }
            }
        } footer: { Text(byEmail ? "Administrators invite and remove people and see every collection." : "Administrators invite and remove people.") }
        if !byEmail || role == .member {
            Section("Collections") { AccessRows(collections: collections) { access[$0] } change: { access[$0] = $1 } }
        }
        if let failure {
            Section { FailureCard(failure: failure).bare() }
        }
        Section {
            PrimaryButton(title: byEmail ? "Invite" : "Create a link", icon: byEmail ? "paperplane" : "link", busy: busy) { model.secret(create) }.bare()
                .disabled(byEmail && !email.contains("@"))
        } footer: { if byEmail { Text("After they accept, come back here, compare the words and let them in.") } }
    }

    @ViewBuilder private func result(_ made: Invitation) -> some View {
        Section {
            VStack(spacing: 16) {
                if let picture = QRPicture.make(made.link.absoluteString) {
                    Unseen { Image(uiImage: picture).interpolation(.none).resizable().frame(width: 200, height: 200) }
                        .frame(width: 200, height: 200).padding(12).background(.white, in: .rect(cornerRadius: Theme.control))
                        .accessibilityElement().accessibilityAddTraits(.isImage).accessibilityLabel(Text("QR code"))
                }
                // Not `Label`: a list tints its icon, blue on the blue button, and gives it a wide column.
                HStack(spacing: 12) {
                    ShareLink(item: made.link) { HStack(spacing: 6) { Image(decorative: "square.and.arrow.up").accessibilityHidden(true); Text("Share") }.frame(minHeight: 30) }.glassButton(prominent: true)
                    Button { Shared.copy(made.link.absoluteString) } label: { HStack(spacing: 6) { Image(decorative: "doc.on.doc").accessibilityHidden(true); Text("Copy") }.frame(minHeight: 30) }.glassButton()
                }
                // Not a footer: the row would cut the shadow of the buttons at its edge.
                Text("Works once, until \(made.expires.formatted(.dateTime.day().month().hour().minute().locale(Language.current.locale))). The link is not kept: it is shown only now.")
                    .font(.kwSmall).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true).padding(.horizontal, 16)
            }
            .frame(maxWidth: .infinity).bare()
        }
        Section {
            CodeRow(title: "Organization", code: made.organizationCode)
            CodeRow(title: "Your code", code: made.inviterCode)
        } header: { Text("Codes to compare") } footer: {
            Text("The person sees the same ones before joining. Tell them by voice or in another chat, not where you send the link.")
        }
    }

    private func create() {
        guard let vault = model.vault, !busy else { return }
        busy = true; failure = nil
        Task {
            do {
                if byEmail {
                    try await vault.invite(email: email.trimmingCharacters(in: .whitespaces), to: organizationID, role: role, access: access)
                    dismiss()
                    return
                }
                let invitation = try await vault.invite(to: organizationID, role: role, access: access, lifetime: lifetime)
                withAnimation { made = invitation }
            } catch { failure = Failure(error); refusal += 1 }
            busy = false
        }
    }
}

struct JoinView: View {
    /// A link that was already read by the scanner.
    var scanned: String?
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var link = ""
    @State private var invited: Invited?
    @State private var scanning = false
    @State private var busy = false
    @State private var failure: Failure?
    @State private var refusal = 0

    var body: some View {
        NavigationStack {
            Panels {
                if let invited { offer(invited) } else {
                    Section {
                        TextField("Link", text: $link).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go).onSubmit { open(link) }.disabled(busy)
                        Button { scanning = true } label: { Label("Scan a QR code", image: "qrcode.viewfinder") }.disabled(busy)
                    } footer: { Text("The person who invites you has the link and the QR code.") }
                }
                if let failure {
                    Section { FailureCard(failure: failure).bare() }
                }
                Section {
                    PrimaryButton(title: invited == nil ? "Continue" : "Join", busy: busy) { if let invited { join(invited) } else { open(link) } }
                        .bare().disabled(invited == nil && link.isEmpty)
                }
            }
            .listSectionSpacing(.compact)
            .page().spokenTitle("Join an organization").navigationBarTitleDisplayMode(.inline).refused(refusal)
            .bar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() }.disabled(busy) } }
            .sheet(isPresented: $scanning) { ScannerView(invitations: true) { link = $0; open($0) } }
            .onAppear { if let scanned, link.isEmpty { link = scanned; open(scanned) } }
        }
        .interactiveDismissDisabled(busy)
    }

    @ViewBuilder private func offer(_ invited: Invited) -> some View {
        Section {
            VStack(spacing: 8) {
                Monogram(name: invited.organization, size: 72)
                Text(verbatim: invited.organization).font(.kwSub.weight(.semibold)).multilineTextAlignment(.center)
                Text(invited.role.title).font(.kwSecond).foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity).bare()
        }
        Section {
            CodeRow(title: "Organization", code: invited.organizationCode)
            CodeRow(title: "Who invites", code: invited.inviterCode)
        } header: { Text("Codes to compare") } footer: {
            Text("Ask the person who invites you to read theirs. If they differ, do not join. Items appear after they let you in.")
        }
    }

    private func attempt(_ work: @escaping () async throws -> Void) {
        guard !busy else { return }
        busy = true; failure = nil
        Task {
            do { try await work() } catch { failure = Failure(error); refusal += 1 }
            busy = false
        }
    }

    private func open(_ text: String) {
        guard let vault = model.vault else { return }
        attempt {
            let found = try await vault.open(invitation: text)
            withAnimation { invited = found }
        }
    }

    private func join(_ invited: Invited) {
        attempt {
            model.expectOrganization(invited.organizationID)
            try await model.write { try await $0.accept(invited) }
            dismiss()
        }
    }
}
