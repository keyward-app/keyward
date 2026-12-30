import KeywardPlugins
import SwiftUI

// `@Environment(Model.self)`, `.environment(model)` and `@Bindable` of macOS 14 for the build for macOS 13. Whoever has one of them is
// drawn again after every change of anything observed (`Pulse`). A view that gets an object as a plain `let` is not: write `@Bindable var`.

private struct ObjectKey<Object>: EnvironmentKey, Hashable {
    static var defaultValue: Object? { nil }
}

private extension EnvironmentValues {
    subscript<Object>(object _: ObjectKey<Object>) -> Object? {
        get { self[ObjectKey<Object>.self] }
        set { self[ObjectKey<Object>.self] = newValue }
    }

    /// A value under the type both kinds of `Environment` share.
    subscript<Value>(value path: KeyPath<EnvironmentValues, Value>) -> Value? { self[keyPath: path] }
}

extension View {
    func environment<Object: AnyObject & Observation.Observable>(_ object: Object?) -> some View {
        environment(\.[object: ObjectKey<Object>()], object)
    }
}

@MainActor @propertyWrapper struct Environment<Value>: DynamicProperty {
    /// Nil where the object is missing, which is an error only for the one who reads it.
    @SwiftUI.Environment private var held: Value?
    @ObservedObject private var pulse: Pulse

    init(_ path: KeyPath<EnvironmentValues, Value>) {
        _held = SwiftUI.Environment(\.[value: path])
        pulse = .still
    }

    init(_: Value.Type) where Value: AnyObject & Observation.Observable {
        _held = SwiftUI.Environment(\.[object: ObjectKey<Value>()])
        pulse = .shared
    }

    init<Object: AnyObject & Observation.Observable>(_: Object.Type) where Value == Object? {
        _held = SwiftUI.Environment(\.[value: \.[object: ObjectKey<Object>()]])
        pulse = .shared
    }

    var wrappedValue: Value {
        guard let held else { fatalError("No \(Value.self) in the environment") }
        return held
    }
}

/// `Shared/Watching`: a view of an object in its own `@State` alone.
@MainActor struct Watching: DynamicProperty {
    @ObservedObject private var pulse = Pulse.shared
}

extension View {
    /// The colours are read by views that hold nothing observed, so with another palette all are made anew.
    func repainted() -> some View { modifier(Repainted()) }
}

private struct Repainted: ViewModifier {
    @ObservedObject private var pulse = Pulse.shared
    func body(content: Content) -> some View { content.id(Look.shared.palette) }
}

@MainActor @propertyWrapper @dynamicMemberLookup struct Bindable<Value: AnyObject>: DynamicProperty {
    let wrappedValue: Value
    @ObservedObject private var pulse = Pulse.shared

    init(wrappedValue: Value) { self.wrappedValue = wrappedValue }

    var projectedValue: Self { self }

    subscript<Member>(dynamicMember path: ReferenceWritableKeyPath<Value, Member>) -> Binding<Member> {
        nonisolated(unsafe) let (object, path) = (wrappedValue, path)
        return Binding { object[keyPath: path] } set: { value, transaction in withTransaction(transaction) { object[keyPath: path] = value } }
    }
}
