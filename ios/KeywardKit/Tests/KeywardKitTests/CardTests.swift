import Foundation
import Testing
@testable import KeywardKit

@Test(arguments: [
    ("4242 4242 4242 4242", CardNetwork.visa), ("5555555555554444", .mastercard), ("2223003122003222", .mastercard), ("378282246310005", .amex),
    ("2200 0000 0000 0004", .mir), ("2204999999999999", .mir), ("6759649826438453", .maestro), ("6200000000000005", .unionpay), ("3566002020360505", .jcb),
    ("30569309025904", .diners), ("6011111111111117", .discover), ("6362970000457013", .elo), ("6521500000000000", .rupay), ("9792030394440796", .troy),
])
func aCardIsKnownByItsFirstDigits(_ number: String, _ network: CardNetwork) {
    #expect(CardNetwork(number: number) == network)
}

@Test(arguments: ["", "42424", "0000000000000000", "abcdef", "2205000000000000", "٤٢٤٢٤٢"])
func whatIsNotACardIsNoNetwork(_ number: String) { #expect(CardNetwork(number: number) == nil) }

@Test func theBrandFieldHelpsOut() {
    #expect(CardNetwork(brand: "American Express") == .amex && CardNetwork(brand: "МИР") == .mir && CardNetwork(brand: "Visa") == .visa)
    #expect(CardNetwork(brand: "Other") == nil)
}

@Test func aPaymentSystemMayBeTheBankItself() {
    #expect(Bank(id: "au-ae", name: "American Express AU").network == .amex && Bank(id: "us-discover", name: "Discover").network == .discover)
    #expect(Bank(id: "us-amex", name: "American Expreess").network == .amex)
    #expect(Bank(id: "ru-sberbank", name: "Сбербанк").network == nil)
}

@Test func aBankIsFoundInTheServersList() throws {
    let list = BankList(try JSON.exact(Data(#"{"banks":[{"id":"ru-sberbank","name":"Сбербанк","bins":[[402333,1],[402400,3]]},{"id":"x"}]}"#.utf8)))
    #expect(list.bank(402333)?.id == "ru-sberbank" && list.bank(402402)?.name == "Сбербанк")
    #expect(list.bank(402334) == nil && list.bank(402403) == nil && list.bank(402399) == nil)
}
