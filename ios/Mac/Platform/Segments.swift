import SwiftUI

/// One of two or three short words, in a capsule: the control of the system has square corners.
struct Segments<Value: Hashable, Content: View>: View {
    let title: LocalizedStringKey
    @Binding var selection: Value
    let content: Content
    @Environment(\.isOnGround) private var ground
    @Namespace private var space
    @Environment(\.accessibilityReduceMotion) private var still

    init(_ title: LocalizedStringKey, selection: Binding<Value>, @ViewBuilder content: () -> Content) {
        (self.title, _selection, self.content) = (title, selection, content())
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(subviews: content) { word in
                let value = word.containerValues.tag(for: Value.self), chosen = value == selection
                Button { if let value { withAnimation(still ? nil : .snappy(duration: 0.2)) { selection = value } } } label: {
                    word.font(.kwSecond.weight(.medium)).lineLimit(1).foregroundStyle(chosen ? Theme.mainOn : Theme.dim).padding(.horizontal, 12).frame(maxWidth: .infinity, minHeight: 32)
                        .background { if chosen { Capsule().fill(Theme.main).matchedGeometryEffect(id: "chosen", in: space) } }
                        .hovers(in: .capsule, on: !chosen).contentShape(.capsule)
                }
                .buttonStyle(Press()).accessibilityAddTraits(chosen ? .isSelected : [])
            }
        }
        .padding(4).background(ground ? Theme.panel : Theme.group, in: .capsule).accessibilityElement(children: .contain).accessibilityLabel(Text(title))
    }
}
