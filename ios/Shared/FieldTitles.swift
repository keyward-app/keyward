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
