import KeywardKit
import SwiftUI

/// What the tabs over the attachments sort them by.
enum AttachmentKind: CaseIterable {
    case media, pdf, text, music, archive, file

    private static let known: [AttachmentKind: Set<String>] = [
        .media: ["jpg", "jpeg", "png", "heic", "heif", "webp", "bmp", "tif", "tiff", "gif", "mp4", "mov", "m4v"],
        .pdf: ["pdf"],
        .text: ["txt", "md", "log", "env", "pem", "key", "pub", "crt", "cer", "conf", "cfg", "ini", "toml", "yml", "yaml", "json", "xml", "csv", "html", "htm", "svg", "sql", "sh", "ovpn", "rtf"],
        .music: ["mp3", "m4a", "aac", "wav", "aiff", "flac", "ogg", "opus"],
        .archive: ["zip", "rar", "7z", "tar", "gz", "tgz", "bz2", "xz"],
    ]

    init(_ name: String) {
        let type = (name as NSString).pathExtension.lowercased()
        self = Self.known.first { $0.value.contains(type) }?.key ?? .file
    }

    var title: LocalizedStringKey {
        switch self {
        case .media: "Media"
        case .pdf: "PDF"
        case .text: "Texts"
        case .music: "Music"
        case .archive: "Archives"
        case .file: "Files"
        }
    }
}

extension Attachment { var kind: AttachmentKind { AttachmentKind(fileName) } }

/// The tabs: one capsule that scrolls sideways when they do not fit.
struct AttachmentTabs: View {
    let kinds: [(kind: AttachmentKind, count: Int)]
    let chosen: AttachmentKind
    let choose: (AttachmentKind) -> Void
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var still

    var body: some View {
        ScrollViewReader { scroll in
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 0) {
                    ForEach(kinds, id: \.kind) { kind, count in
                        Button { withAnimation(still ? .easeOut(duration: 0.16) : .spring(duration: 0.3, bounce: 0.1)) { choose(kind) } } label: {
                            HStack(spacing: 5) {
                                Text(kind.title).font(.subheadline.weight(.semibold))
                                Text(count, format: .number).font(.footnote).monospacedDigit()
                            }
                            .foregroundStyle(kind == chosen ? Theme.mainOn : Theme.dim)
                            .padding(.horizontal, 14).frame(minWidth: 44, minHeight: 44)
                            .background { if kind == chosen { Capsule().fill(Theme.main).padding(.vertical, 4).matchedGeometryEffect(id: "chosen", in: space) } }
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain).id(kind)
                        .accessibilityAddTraits(kind == chosen ? .isSelected : [])
                    }
                }
                .padding(.horizontal, 4)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
            .onChange(of: chosen) { withAnimation(.easeOut(duration: 0.25)) { scroll.scrollTo(chosen, anchor: .center) } }
        }
        .background(Theme.cell, in: .capsule).clipShape(.capsule)
        .fixedSize(horizontal: false, vertical: true)
        .sensoryFeedback(.selection, trigger: chosen)
    }
}

/// A file by its type; a PDF by its first page.
struct FileBadge: View {
    let attachment: Attachment
    let page: UIImage?

    var body: some View {
        let type = (attachment.fileName as NSString).pathExtension.lowercased()
        Circle().fill(Theme.fill)
            .overlay {
                if let page { Unseen(fills: true) { Color.white.overlay(alignment: .top) { Image(uiImage: page).resizable().scaledToFill() }.clipped() } }
                else if attachment.kind == .music { Image(decorative: "play.fill").font(.title3) }
                else if type.isEmpty || type.count > 5 { Image(decorative: "doc.fill") }
                else { Text(verbatim: type).font(.footnote.weight(.semibold)).minimumScaleFactor(0.7).lineLimit(1).padding(.horizontal, 5) }
            }
            .foregroundStyle(Theme.dim).frame(width: 44, height: 44).clipShape(.circle).accessibilityHidden(true)
    }
}
