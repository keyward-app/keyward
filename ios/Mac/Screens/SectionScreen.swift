import SwiftUI

/// The screens that take the whole place beside the sidebar. A section gets its Mac view by a line here.
struct SectionScreen: View {
    let section: Desk.Section

    var body: some View {
        NavigationStack {
            switch section {
            case .codes: CodesView()
            case .passkeys: PasskeysView()
            case .files: AttachmentsScreen(item: nil) { $0() }
            case .folders: FoldersView()
            case .trash: TrashView()
            case .settings: SettingsView()
            // These have a list panel: `MainView`.
            case .all, .favorites, .place: EmptyView()
            }
        }
    }
}
