#if os(macOS)
/// Which part of a card a field of a payment form asks for.
enum CardSlot: Equatable, Sendable {
    case number, code, holder
    /// The month and the year in one field; `long` when it wants four digits of the year.
    case expiry(long: Bool)
    case month
    /// `short` when it wants two digits of the year.
    case year(short: Bool)

    /// By the label, the placeholder and the page's `id`; nil for a field that is no part of a card.
    init?(captions: String) {
        let low = captions.lowercased()
        let words = Set(low.split { !$0.isLetter && !$0.isNumber }.map(String.init))
        func word(_ any: String...) -> Bool { !words.isDisjoint(with: any) }
        func part(_ any: String...) -> Bool { any.contains { low.contains($0) } }

        if word("cvc", "cvv", "cvc2", "cvv2", "csc", "cvn") || part("security code", "securitycode", "card code", "код безоп") { self = .code; return }
        let month = word("mm", "month", "мм", "месяц") || part("expmonth")
        let year = word("yy", "yyyy", "year", "гг", "гггг", "год") || part("expyear")
        let expiry = word("exp", "expiry", "expiration", "expires", "срок") || part("expir", "expdate", "valid thru", "valid until")
        if (month && year) || (expiry && !month && !year) { self = .expiry(long: word("yyyy", "гггг")); return }
        if month { self = .month; return }
        if year { self = .year(short: word("yy", "гг")); return }
        // A placeholder that draws a number in groups says it plainly.
        if (word("card") && word("number", "no", "num"))
            || part("cardnumber", "cc-number", "ccnumber", "номер карт", "1234 1234", "0000 0000", "•••• ••••") { self = .number; return }
        if word("cardholder", "holder") || part("name on card", "nameoncard", "cc-name", "ccname", "владел", "имя на карт") { self = .holder; return }
        return nil
    }
}

enum CardWords {
    private static let months = [["jan", "янв"], ["feb", "фев"], ["mar", "мар"], ["apr", "апр"], ["may", "май", "мая"], ["jun", "июн"],
                                 ["jul", "июл"], ["aug", "авг"], ["sep", "сен"], ["oct", "окт"], ["nov", "ноя"], ["dec", "дек"]]
    private static let names = ["January", "February", "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]

    static func digits(_ text: String) -> String { text.filter { ("0"..."9").contains($0) } }

    private static func leadingNumber(_ text: Substring) -> Int? { Int(text.prefix { ("0"..."9").contains($0) }) }

    /// Does a list's item mean this month? `03`, `3`, `03 - March`, `Mar`, `март` all do.
    static func month(_ title: String, is month: Int) -> Bool {
        let low = title.lowercased().drop(while: \.isWhitespace)
        if let number = leadingNumber(low) { return number == month }
        return (1...12).contains(month) && months[month - 1].contains { low.hasPrefix($0) }
    }

    static func year(_ title: String, is year: Int) -> Bool {
        guard let number = leadingNumber(title.drop(while: \.isWhitespace)) else { return false }
        return number == (number >= 100 ? year : year % 100)
    }

    /// The ways a list may write a month.
    static func spellings(ofMonth month: String) -> [String] {
        let number = Int(month) ?? 0
        return [padded(number), String(number)] + ((1...12).contains(number) ? [names[number - 1]] : [])
    }

    static func padded(_ number: Int) -> String { number < 10 ? "0\(number)" : String(number) }
}
#endif
