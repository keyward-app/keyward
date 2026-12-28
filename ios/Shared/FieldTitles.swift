import KeywardKit
import SwiftUI

func fieldTitle(_ name: String) -> LocalizedStringKey {
    switch name {
    case "username": "Username"
    case "password": "Password"
    case "totp": "One-time code secret"
    case "cardholderName": "Name on card"
    case "number": "Number"
    case "expMonth": "Expiry month"
    case "expYear": "Expiry year"
    case "code": "Security code"
    case "brand": "Brand"
    case "title": "Title"
    case "firstName": "First name"
    case "middleName": "Middle name"
    case "lastName": "Last name"
    case "email": "Email"
    case "phone": "Phone"
    case "company": "Company"
    case "address1": "Address"
    case "address2": "Address, line 2"
    case "address3": "Address, line 3"
    case "city": "City"
    case "state": "State or region"
    case "postalCode": "Postal code"
    case "country": "Country"
    case "ssn": "Social security number"
    case "passportNumber": "Passport number"
    case "licenseNumber": "License number"
    case "publicKey": "Public key"
    case "keyFingerprint": "Fingerprint"
    case "privateKey": "Private key"
    default: LocalizedStringKey(name)
    }
}

extension ItemKind {
    var icon: String {
        switch self {
        case .login: "globe"
        case .note: "doc.text"
        case .card: "creditcard"
        case .identity: "person.text.rectangle"
        case .sshKey: "key.horizontal"
        }
    }

    var single: LocalizedStringKey {
        switch self {
        case .login: "Login"
        case .note: "Note"
        case .card: "Card"
        case .identity: "Identity"
        case .sshKey: "SSH key"
        }
    }
}

extension Item {
    /// `[Work] GitLab` reads as GitLab with a small "Work" under it.
    var label: (title: String, tag: String?) {
        guard name.hasPrefix("["), let end = name.firstIndex(of: "]") else { return (name, nil) }
        let tag = name[name.index(after: name.startIndex)..<end].trimmingCharacters(in: .whitespaces)
        let title = name[name.index(after: end)...].trimmingCharacters(in: .whitespaces)
        return tag.isEmpty || title.isEmpty ? (name, nil) : (title, tag)
    }
}
