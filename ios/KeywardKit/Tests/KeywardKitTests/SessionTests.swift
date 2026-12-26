import Foundation
import Testing
@testable import KeywardKit

@Suite struct SessionTests {
    private func session(_ id: String, _ address: String?, _ country: String?, _ family: Session.Family = .phone) -> Session {
        Session(id: id, name: nil, family: family, isCurrent: false, began: nil, seen: nil, address: address,
                place: country.map { Session.Place(country: $0, city: nil) })
    }

    @Test func groupsKeepTheOrderAndTheUnknownComesLast() {
        let all = [session("1", nil, nil), session("2", "1.1.1.1", "DE"), session("3", "2.2.2.2", "FR"), session("4", "3.3.3.3", "DE")]
        let places = Session.grouped(all, by: .place)
        #expect(places.map { $0.sessions.map(\.id) } == [["2", "4"], ["3"], ["1"]])
        #expect(places.last?.id == .place(nil))
        #expect(Session.grouped(all, by: .address).count == 4)
        #expect(Session.grouped(all, by: .device).map(\.id) == [.device(.phone)])
    }

    @Test func datesOfBothServersAreRead() {
        #expect(Session.date("2026-12-26T00:42:43Z") != nil)
        #expect(Session.date("2026-12-26T00:42:43.123456Z") != nil)
        #expect(Session.date(.null) == nil)
    }
}
