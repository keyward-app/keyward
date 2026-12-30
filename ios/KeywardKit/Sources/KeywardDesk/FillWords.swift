#if os(macOS)
import KeywardFill

extension FillError {
    public var title: Words {
        switch self {
        case .noAccess: Words("keyward may not type yet")
        case .excluded: Words("This field is never typed")
        case .noSuchField: Words("The item has no such field")
        case .passwordHidden: Words("The password is hidden")
        case .needsReprompt: Words("The master password is needed")
        case .nothingToType: Words("There is nothing to type")
        case .noTarget: Words("There is nowhere to type")
        case .noLoginForm: Words("This is not a login form")
        case .targetChanged: Words("Filling has stopped")
        case .keyboard: Words("macOS did not take the keys")
        }
    }

    public var text: Words {
        switch self {
        case .noAccess: Words("Allow it in System Settings › Privacy & Security › Accessibility.")
        case .excluded: Words("Its name begins with an underscore or with “kw-”.")
        case .noSuchField: Words("It was changed meanwhile. Choose once more.")
        case .passwordHidden: Words("The organization shares this item without showing its password.")
        case .needsReprompt: Words("This item asks for the password again.")
        case .nothingToType: Words("What was chosen is empty, or the form has no place for it.")
        case .noTarget: Words("Click a field in another application and press the shortcut again.")
        case .noLoginForm: Words("Fill the username and the password one at a time, each with the cursor in its field.")
        case .targetChanged: Words("Another application, page or field is in front now. What was typed before that is still there.")
        case .keyboard: Words("Try once more.")
        }
    }
}

extension FillMode {
    /// Nil for a field of the item's own, which has its own name.
    public var words: Words? {
        switch self {
        case .both: Words("Username and password")
        case .username: Words("Username")
        case .password: Words("Password")
        case .totp: Words("Code")
        case .card: Words("Whole card")
        case .custom: nil
        }
    }
}

extension HotKeyError {
    public var words: Words {
        switch self {
        case .taken: Words("Another application holds this shortcut. Choose another one, or free it there.")
        case .takenBySystem: Words("This is a shortcut of macOS. Choose another one, or turn it off in System Settings › Keyboard.")
        case .failed(let code): Words("macOS refused this shortcut (%@).", String(code))
        }
    }
}
#endif
