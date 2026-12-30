import SwiftUI

/// The names of SwiftUI's fields. On a Mac the words in an empty field are as dark as what is typed there; on iOS they are faint.
struct SecureField: View {
    let title: LocalizedStringKey
    @Binding var text: String

    init(_ title: LocalizedStringKey, text: Binding<String>) { (self.title, _text) = (title, text) }

    var body: some View { SwiftUI.SecureField(title, text: $text, prompt: Text(title).foregroundStyle(Theme.faint)) }
}

extension TextField where Label == Text {
    @MainActor init(_ title: LocalizedStringKey, text: Binding<String>) { self.init(title, text: text, prompt: Text(title).foregroundStyle(Theme.faint)) }
}

/// Steps without the marks that a Mac draws under the line.
struct Slider: View {
    @Binding var value: Double
    let bounds: ClosedRange<Double>
    let step: Double

    init(value: Binding<Double>, in bounds: ClosedRange<Double>, step: Double) { (_value, self.bounds, self.step) = (value, bounds, step) }

    var body: some View {
        SwiftUI.Slider(value: Binding { value } set: { value = min(max(bounds.lowerBound + ((($0 - bounds.lowerBound) / step).rounded() * step), bounds.lowerBound), bounds.upperBound) }, in: bounds)
            .accessibilityAdjustableAction { way in
                switch way {
                case .increment: value = min(value + step, bounds.upperBound)
                case .decrement: value = max(value - step, bounds.lowerBound)
                @unknown default: break
                }
            }
    }
}
