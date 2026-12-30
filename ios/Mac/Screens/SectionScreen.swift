import SwiftUI

/// The screens of the middle column besides the lists of items. A section gets its Mac view by a line here.
struct SectionScreen: View {
    let section: Desk.Section

    var body: some View {
        switch section {
        case .codes: CodesView()
        case .passkeys: PasskeysView()
        case .files: AttachmentsScreen(item: nil) { $0() }
        case .folders: FoldersView()
        case .plugins: PluginStateView()
        case .plugin(let id): PluginSection(id: id)
        case .trash: TrashView()
        case .settings: SettingsView()
        // These have a list of their own: `MainView`.
        case .all, .favorites, .safety, .security, .place: EmptyView()
        }
    }
}
