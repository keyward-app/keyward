import KeywardDaemon
import KeywardPlugins
import SwiftUI
import UniformTypeIdentifiers

/// What can be installed, what is, and from where it comes.
struct PluginShelf: View {
    @Environment(PluginDesk.self) private var plugins
    @State private var offers: [PluginOffer]?
    @State private var asking = Asking()
    @State private var opened: Opened?
    @State private var picking = false
    @State private var removing: PluginInfo?

    enum Opened: Identifiable {
        case offer(PluginOffer), file(URL)
        var id: String { switch self { case .offer(let offer): offer.url; case .file(let file): file.path } }
    }

    var body: some View {
        let removable = plugins.hub.plugins.filter(\.isRemovable)
        Panels {
            if let why = asking.refusal { Section { ErrorLine(text: why).bare() } }
            if let offers {
                let updates = offers.filter(\.isUpdate), others = offers.filter { $0.installed == nil }
                if !updates.isEmpty { Section { ForEach(updates) { row($0) } } header: { Text("Updates") } }
                Section {
                    ForEach(others) { row($0) }
                    if others.isEmpty { Text("Nothing more to install").foregroundStyle(Theme.dim) }
                } header: { Text("Catalogue") } footer: { if offers.contains(where: \.isStale) { Text("A source does not answer: this is what it offered before.") } }
            } else if asking.isBusy { Section { ProgressView().frame(maxWidth: .infinity) } }
            if !removable.isEmpty {
                Section {
                    ForEach(removable) { plugin in
                        HStack(spacing: 12) {
                            Image(decorative: PluginIcon.name(plugin.icon)).foregroundStyle(Theme.accent).frame(width: 22)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(verbatim: plugin.title)
                                Text(verbatim: plugin.version).font(.kwSmall).foregroundStyle(Theme.dim)
                            }
                            Spacer(minLength: 0)
                            Button("Remove…") { removing = plugin }.glassButton().disabled(asking.isBusy)
                        }
                    }
                } header: { Text("Installed") }
            }
            Section {
                Button { picking = true } label: { Label("Install from a file or folder…", image: "folder") }
                NavigationLink { PluginSourcesView() } label: { Label("Sources", image: "link") }
            }
        }
        .page().spokenTitle("Plugins")
        .toolbar { ToolbarItem(placement: .primaryAction) { Button("Check again", image: .arrowClockwise) { Task { await load(refresh: true) } }.disabled(asking.isBusy) } }
        .task { await load(refresh: false) }
        .fileImporter(isPresented: $picking, allowedContentTypes: [.folder, .zip, .gzip]) { if case .success(let file) = $0 { opened = .file(file) } }
        .sheet(item: $opened, onDismiss: { Task { await load(refresh: false) } }) { InstallSheet(what: $0) }
        .confirmationDialog("Remove \(removing?.title ?? "")?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { plugin in
            Button("Remove", role: .destructive) { Task { await remove(plugin) } }
            Button("Cancel", role: .cancel) {}
        } message: { _ in Text("Its settings are erased with it.") }
    }

    private func row(_ offer: PluginOffer) -> some View {
        Button { opened = .offer(offer) } label: {
            HStack(spacing: 12) {
                Image(decorative: PluginIcon.name(offer.icon)).foregroundStyle(Theme.accent).frame(width: 22)
                VStack(alignment: .leading, spacing: 1) {
                    Text(verbatim: offer.title)
                    Text(verbatim: plugins.hub.say(.key(offer.about), of: offer.id)).font(.kwSmall).foregroundStyle(Theme.dim).lineLimit(2)
                    if offer.withdrawn != nil { Text("Withdrawn by its publisher").font(.kwSmall).foregroundStyle(Theme.rose) }
                }
                Spacer(minLength: 0)
                Text(verbatim: offer.installed.map { "\($0) → \(offer.version)" } ?? offer.version).font(.kwSmall).foregroundStyle(Theme.dim)
            }
            .contentShape(.rect)
        }
        .buttonStyle(Press()).disabled(offer.withdrawn != nil)
    }

    private func load(refresh: Bool) async { await asking.run(plugins) { offers = try await plugins.admin.offers(refresh: refresh) } }
    private func remove(_ plugin: PluginInfo) async {
        await asking.run(plugins) {
            try await plugins.admin.remove(plugin.id)
            await plugins.session.refresh()
            offers = try await plugins.admin.offers(refresh: false)
        }
    }
}

/// The five words of a publisher's key, to be compared with those the publisher shows.
struct KeyWords: View {
    let words: [String]
    var body: some View { Text(verbatim: words.joined(separator: " ")).font(.kwMono).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) }
}

/// From a line of the catalogue or a file to an installed plugin: whom to trust, what it asks for, and only then the finger.
private struct InstallSheet: View {
    let what: PluginShelf.Opened
    @Environment(PluginDesk.self) private var plugins
    @Environment(\.dismiss) private var dismiss
    @State private var look: PluginLook?
    @State private var trusted = false
    @State private var asking = Asking()

    var body: some View {
        NavigationStack {
            Panels {
                if let look { shown(look) }
                else if let offer, !offer.isTrusted, !trusted { stranger(offer) }
                else if asking.refusal == nil { Section { ProgressView().frame(maxWidth: .infinity) } footer: { Text("The service takes the package in and checks it. Nothing of it runs.") } }
                if let why = asking.refusal { Section { ErrorLine(text: why).bare() } }
            }
            .page().barTitle(offer?.title ?? look?.plugin.title ?? "")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
        .task { if offer?.isTrusted ?? true { await take() } }
    }

    private var offer: PluginOffer? { if case .offer(let offer) = what { offer } else { nil } }

    @ViewBuilder private func stranger(_ offer: PluginOffer) -> some View {
        Section {
            LabeledContent { Text(verbatim: offer.publisher) } label: { Text("Publisher") }
            LabeledContent { Text(verbatim: offer.source).textSelection(.enabled) } label: { Text("Source") }
            KeyWords(words: offer.words)
        } header: { Text("You have not trusted this publisher yet") } footer: { Text("Compare these words with those the publisher shows on its own site. Trust covers all of its plugins, and each still asks for its rights.") }
        Section { PrimaryButton(title: "Trust this publisher", icon: "checkmark.shield", busy: asking.isBusy) { Task { await trust(offer) } }.bare() }
    }

    @ViewBuilder private func shown(_ look: PluginLook) -> some View {
        Section {
            if let installed = look.installed { LabeledContent { Text(verbatim: "\(installed) → \(look.plugin.version)") } label: { Text("Version") } }
            else { LabeledContent { Text(verbatim: look.plugin.version) } label: { Text("Version") } }
            if look.plugin.isUnverified { Label { Text("The package is not signed: nobody vouches for who made it.") } icon: { Image("exclamationmark.shield.fill").foregroundStyle(Theme.rose) }.foregroundStyle(Theme.rose) }
            else { LabeledContent { Text(verbatim: look.publisher) } label: { Text("Publisher") } }
            if look.replaces { Label { Text("It replaces a plugin that this publisher has not signed. It starts off and asks for its rights anew.") } icon: { Image("exclamationmark.shield.fill").foregroundStyle(Theme.rose) }.foregroundStyle(Theme.rose) }
        }
        PluginRights(plugin: look.plugin)
        Section { PrimaryButton(title: look.installed == nil ? "Install" : look.replaces ? "Replace" : "Update", icon: "arrow.down", busy: asking.isBusy) { Task { await install(look) } }.bare() }
            footer: { Text("A new plugin is off until you turn it on in the sidebar. An update that asks for more waits there too.") }
    }

    private func take() async {
        let from = switch what { case .offer(let offer): offer.url; case .file(let file): file.path }
        await asking.run(plugins) { look = try await plugins.admin.look(at: from) }
    }
    private func trust(_ offer: PluginOffer) async {
        trusted = await asking.run(plugins) { try await plugins.admin.trust(offer.publisher, words: offer.words) }
        if trusted { await take() }
    }
    private func install(_ look: PluginLook) async {
        let done = await asking.run(plugins) {
            // The mark serves once: after a refusal the package is shown anew.
            do { try await plugins.admin.install(look) } catch { self.look = nil; throw error }
            await plugins.session.refresh()
        }
        if done { dismiss() } 
    }
}

/// The addresses the catalogue is put together from.
private struct PluginSourcesView: View {
    @Environment(PluginDesk.self) private var plugins
    @State private var sources: [String]?
    @State private var asking = Asking()
    @State private var adds = false
    @State private var removing: String?

    var body: some View {
        Panels {
            Section {
                ForEach(sources ?? [], id: \.self) { source in
                    HStack {
                        Text(verbatim: source).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        Spacer(minLength: 0)
                        // An empty list is the first source again.
                        if (sources?.count ?? 0) > 1 { Button("Remove…") { removing = source }.glassButton().disabled(asking.isBusy) }
                    }
                }
                if sources == nil, asking.refusal == nil { ProgressView().frame(maxWidth: .infinity) }
                if let why = asking.refusal { ErrorLine(text: why) }
            } footer: { Text("A source only lists plugins. Whose plugins are installed is decided by trust in the publisher.") }
            Section { Button { adds = true } label: { Label("Add a source…", image: "plus") }.disabled(sources == nil) }
        }
        .page().spokenTitle("Sources")
        .task { await asking.run(plugins) { sources = try await plugins.admin.sources() } }
        .sheet(isPresented: $adds) { AddSource(was: sources ?? []) { sources = $0 } }
        .confirmationDialog("Remove this source?", isPresented: Binding { removing != nil } set: { if !$0 { removing = nil } }, titleVisibility: .visible, presenting: removing) { source in
            Button("Remove", role: .destructive) { Task { await remove(source) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text(verbatim: $0) }
    }

    private func remove(_ source: String) async {
        guard let was = sources else { return }
        await asking.run(plugins) {
            do { sources = try await plugins.admin.setSources(was.filter { $0 != source }, was: was) }
            catch {
                // Changed elsewhere, perhaps: the next try starts from what is there.
                if let now = try? await plugins.admin.sources() { sources = now }
                throw error
            }
        }
    }
}

private struct AddSource: View {
    let was: [String]
    let done: ([String]) -> Void
    @Environment(PluginDesk.self) private var plugins
    @Environment(\.dismiss) private var dismiss
    @State private var address = "https://"
    @State private var asking = Asking()

    var body: some View {
        NavigationStack {
            Panels {
                Section { Field(title: "Address", text: $address, keyboard: .URL).bare() } footer: { Text("Of a list of plugins, as its publisher gives it.") }
                Section {
                    PrimaryButton(title: "Add", icon: "plus", busy: asking.isBusy) { Task { await add() } }.disabled(address.count < 10).bare()
                    if let why = asking.refusal { ErrorLine(text: why).bare() }
                }
            }
            .page().spokenTitle("Add a source")
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
    private func add() async {
        let new = address.trimmingCharacters(in: .whitespacesAndNewlines)
        if await asking.run(plugins, { done(try await plugins.admin.setSources(was + [new], was: was)) }) { dismiss() }
    }
}
