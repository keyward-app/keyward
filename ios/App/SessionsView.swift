import KeywardKit
import SwiftUI

/// Where the account is signed in. Shows only what the server of this account can tell and do.
struct SessionsView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("sessionGrouping", store: Shared.defaults) private var grouping = Session.Grouping.place
    @State private var sessions: [Session] = []
    @State private var loaded = false
    @State private var busy = false
    @State private var failure: Failure?
    @State private var ending: [Session] = []
    @State private var leavingAll = false
    /// Groups opened in full: an account may have a hundred sessions of one kind.
    @State private var open: Set<Session.Group.Kind> = []
    @State private var password = ""

    private var others: [Session] { sessions.filter { !$0.isCurrent } }
    private var endsOne: Bool { model.vault?.endsOneSession == true }
    /// Without addresses there is only the kind of device to group by.
    private var by: Session.Grouping { sessions.contains { $0.address != nil } ? grouping : .device }

    var body: some View {
        Panels {
            if let failure {
                Section { FailureCard(failure: failure).listRowInsets(EdgeInsets()).listRowBackground(Color.clear) }
            }
            if !loaded, failure == nil {
                Section { HStack { Spacer(); ProgressView(); Spacer() } }
            }
            if let own = sessions.first(where: \.isCurrent) {
                Section("This device") { row(own) }
            }
            if endsOne, !others.isEmpty {
                Section {
                    Button(role: .destructive) { ending = others } label: {
                        Label("End all other sessions", image: "arrow.right.square").foregroundStyle(Theme.rose)
                    }
                    .disabled(busy)
                }
            } else if loaded, !endsOne {
                Section {
                    Button(role: .destructive) { leavingAll = true } label: {
                        Label("Sign out everywhere", image: "arrow.right.square").foregroundStyle(Theme.rose)
                    }
                    .disabled(busy)
                } footer: {
                    Text("This server does not tell IP addresses and cannot end a single session.")
                }
            }
            if others.count > 1, sessions.contains(where: { $0.address != nil }) {
                Picker("Group by", selection: $grouping) {
                    Text("Place").tag(Session.Grouping.place)
                    Text("IP address").tag(Session.Grouping.address)
                    Text("Device").tag(Session.Grouping.device)
                }
                .pickerStyle(.segmented).listRowInsets(EdgeInsets()).listRowBackground(Color.clear)
            }
            ForEach(Session.grouped(others, by: by)) { group in
                Section {
                    let short = group.sessions.count > 5 && !open.contains(group.id)
                    ForEach(short ? Array(group.sessions.prefix(3)) : group.sessions) { row($0) }
                    if short {
                        Button("Show all \(group.sessions.count)") { open.insert(group.id) }
                    }
                } header: {
                    HStack {
                        Text(verbatim: title(group.id))
                        Spacer()
                        if endsOne, group.sessions.count > 1 {
                            Button("End all \(group.sessions.count)") { ending = group.sessions }.font(.footnote).disabled(busy)
                        }
                    }
                    .textCase(nil)
                }
            }
            if loaded, failure == nil, others.isEmpty {
                Section { Text("You are signed in only here.").foregroundStyle(.secondary) }
            }
        }
        .listSectionSpacing(.compact)
        .page().spokenTitle("Sessions").navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
        .confirmationDialog(ending.count == 1 ? "End this session?" : "End \(ending.count) sessions?",
                            isPresented: Binding { !ending.isEmpty } set: { if !$0 { ending = [] } }, titleVisibility: .visible) {
            let chosen = ending
            Button("End", role: .destructive) { Task { await end(chosen) } }
        } message: {
            Text("Signing in there again will need the master password.")
        }
        .alert("Sign out of all devices?", isPresented: $leavingAll) {
            SecureField("Master password", text: $password)
            Button("Sign out everywhere", role: .destructive) {
                let typed = password; password = ""
                Task { await leaveAll(typed) }
            }
            Button("Cancel", role: .cancel) { password = "" }
        } message: {
            Text("Every session ends, including this one.")
        }
    }

    private func row(_ session: Session) -> some View {
        NavigationLink { SessionView(session: session, end: endsOne && !session.isCurrent ? { await end([session]) } : nil) } label: {
            HStack(spacing: 12) {
                if let brand = session.name.flatMap(Brand.device) { BrandLogo(brand: brand, size: 36) }
                else { Monogram(name: "", icon: symbol(session.family), size: 36) }
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: session.name ?? name(session.family)).lineLimit(1)
                    if let line = whereabouts(session) { Text(verbatim: line).font(.footnote).foregroundStyle(.secondary).lineLimit(1) }
                    if let seen = session.seen, !session.isCurrent {
                        Text("Active \(seen.formatted(.relative(presentation: .named)))").font(.footnote).foregroundStyle(.secondary)
                    } else if let began = session.began, session.seen == nil {
                        Text("Signed in \(began.formatted(date: .abbreviated, time: .omitted))").font(.footnote).foregroundStyle(.secondary)
                    }
                }
            }
        }
        .swipeActions {
            if endsOne, !session.isCurrent { Button("End") { ending = [session] }.tint(Theme.danger) }
        }
    }

    /// What the section's header does not already say.
    private func whereabouts(_ session: Session) -> String? {
        let parts = [by == .place && !session.isCurrent ? nil : session.place.map(name), by == .address && !session.isCurrent ? nil : session.address]
        return parts.compactMap(\.self).isEmpty ? nil : parts.compactMap(\.self).joined(separator: " · ")
    }

    private func title(_ kind: Session.Group.Kind) -> String {
        switch kind {
        case .place(let place): place.map(name) ?? String(spoken: "Unknown place")
        case .address(let address): address ?? String(spoken: "Unknown address")
        case .device(let family): name(family)
        }
    }

    private func load() async {
        guard let vault = model.vault else { return }
        do { sessions = try await vault.sessions(); failure = nil; loaded = true } catch { failure = Failure(error) }
    }

    private func end(_ chosen: [Session]) async {
        guard let vault = model.vault else { return }
        busy = true
        defer { busy = false }
        do { try await vault.endSessions(chosen.map(\.id)) } catch { failure = Failure(error); return }
        await load()
    }

    private func leaveAll(_ password: String) async {
        guard let vault = model.vault else { return }
        busy = true
        defer { busy = false }
        do {
            try await vault.signOutEverywhere(password: password)
            await model.signOut()
        } catch { failure = Failure(error) }
    }
}

private struct SessionView: View {
    @Environment(\.dismiss) private var dismiss
    let session: Session
    let end: (() async -> Void)?
    @State private var asking = false
    @State private var busy = false

    var body: some View {
        Panels {
            Section {
                LabeledContent("Device") { Text(verbatim: name(session.family)) }
                if let place = session.place { LabeledContent("Place") { Text(verbatim: name(place)) } }
                if let address = session.address { LabeledContent("IP address") { Text(verbatim: address).textSelection(.enabled) } }
                if let first = session.firstAddress, first != session.address {
                    LabeledContent("IP at sign-in") { Text(verbatim: first).textSelection(.enabled) }
                }
            } footer: {
                if session.place != nil { Text("The place is guessed from the IP address and may be wrong, above all with a VPN.") }
            }
            Section {
                if let began = session.began { LabeledContent("Signed in") { Text(began, format: .dateTime.day().month().year().hour().minute()) } }
                if let seen = session.seen { LabeledContent("Last active") { Text(seen, format: .dateTime.day().month().year().hour().minute()) } }
            }
            if end != nil {
                Section {
                    Button(role: .destructive) { asking = true } label: {
                        Label("End the session", image: "arrow.right.square").foregroundStyle(Theme.rose)
                    }
                    .disabled(busy)
                }
            }
        }
        .listSectionSpacing(.compact)
        .page().navigationTitle(Text(verbatim: session.name ?? name(session.family))).navigationBarTitleDisplayMode(.inline)
        .confirmationDialog("End this session?", isPresented: $asking, titleVisibility: .visible) {
            Button("End", role: .destructive) { Task { busy = true; await end?(); dismiss() } }
        } message: {
            Text("Signing in there again will need the master password.")
        }
    }
}

private func name(_ place: Session.Place) -> String {
    let country = Locale.current.localizedString(forRegionCode: place.country) ?? place.country
    return place.city.map { "\($0), \(country)" } ?? country
}

private func name(_ family: Session.Family) -> String {
    switch family {
    case .phone: String(spoken: "Phone")
    case .browser: String(spoken: "Browser")
    case .desktop: String(spoken: "Computer")
    case .commandLine: String(spoken: "Command line")
    case .other: String(spoken: "Other device")
    }
}

private func symbol(_ family: Session.Family) -> String {
    switch family {
    case .phone: "iphone"
    case .browser: "globe"
    case .desktop: "laptopcomputer"
    case .commandLine: "terminal"
    case .other: "questionmark.square.dashed"
    }
}
