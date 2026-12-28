import Foundation

/// The payment system of a card, told by its first digits on the device.
public enum CardNetwork: String, CaseIterable, Sendable {
    case visa, mastercard, amex, mir, maestro, unionpay, jcb, diners, discover, elo, rupay, troy, hipercard, bancontact

    /// Ranges of the first six digits. The first that fits wins, so the narrow ones stand first.
    private static let ranges: [(CardNetwork, [ClosedRange<Int>])] = [
        (.elo, [401178...401179, 431274...431274, 438935...438935, 451416...451416, 457393...457393, 457631...457632, 504175...504175,
                506699...506778, 509000...509999, 627780...627780, 636297...636297, 636368...636368, 650031...650033, 650035...650051,
                650405...650439, 650485...650538, 650541...650598, 650700...650718, 650720...650727, 650901...650920, 651652...651679,
                655000...655019, 655021...655058]),
        (.mir, [220000...220499]),
        (.troy, [979200...979289]),
        (.rupay, [508500...508999, 606985...607984, 608001...608500, 652150...653149, 817200...820199]),
        (.mastercard, [222100...272099, 510000...559999]),
        (.amex, [340000...349999, 370000...379999]),
        (.jcb, [352800...358999]),
        (.diners, [300000...305999, 309500...309599, 360000...369999, 380000...399999]),
        (.discover, [601100...601199, 644000...659999]),
        (.unionpay, [620000...629999, 810000...817199]),
        (.maestro, [500000...509999, 560000...589999, 600000...699999]),
        (.visa, [400000...499999]),
    ]

    public init?(number: String) {
        guard let start = Card.bin(number), let found = Self.ranges.first(where: { $0.1.contains { $0.contains(start) } }) else { return nil }
        self = found.0
    }

    /// By the name in the card's own field.
    init?(brand: String) {
        let name = brand.lowercased().filter(\.isLetter)
        switch name {
        case "americanexpress": self = .amex
        case "мир": self = .mir
        case "dinersclub": self = .diners
        case "chinaunionpay": self = .unionpay
        // "Visa Debit", "World Mastercard".
        case _ where name.contains("visa"): self = .visa
        case _ where name.contains("mastercard"): self = .mastercard
        case _ where name.contains("maestro"): self = .maestro
        default: self.init(rawValue: name)
        }
    }
}

public enum Card {
    /// The first six digits, once there are that many.
    static func bin(_ number: String) -> Int? {
        let digits = number.filter { $0.isASCII && $0.isNumber }
        return digits.count < 6 ? nil : Int(digits.prefix(6))
    }
}

public struct Bank: Equatable, Sendable {
    public let id: String
    public let name: String

    /// The payment system that issues the card itself. The server also lists "American Express AU" and "American Expreess".
    public var network: CardNetwork? { name.hasPrefix("American Exp") ? .amex : CardNetwork(brand: name) }
}

/// Banks whose cards start with the same three digits, as the server lists them.
struct BankList: Sendable {
    private let runs: [(start: Int, count: Int, bank: Bank)]

    init(_ json: JSON) {
        runs = json["banks"].array.flatMap { entry -> [(start: Int, count: Int, bank: Bank)] in
            guard let id = entry["id"].text, let name = entry["name"].text else { return [] }
            return entry["bins"].array.compactMap { run in
                guard run.array.count == 2, let start = run.array[0].int, let count = run.array[1].int else { return nil }
                return (start, count, Bank(id: id, name: name))
            }
        }
    }

    func bank(_ bin: Int) -> Bank? { runs.first { bin >= $0.start && bin - $0.start < $0.count }?.bank }
}

extension Item {
    /// By what is written down, as in the web client, else by the number.
    public var cardNetwork: CardNetwork? {
        guard kind == .card else { return nil }
        return value("brand").flatMap(CardNetwork.init(brand:)) ?? value("number").flatMap(CardNetwork.init(number:))
    }
}
