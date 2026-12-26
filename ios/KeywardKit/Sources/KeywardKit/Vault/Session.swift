import Foundation

/// One sign-in to the account. What a server does not tell stays nil.
public struct Session: Identifiable, Hashable, Sendable {
    public struct Place: Hashable, Sendable {
        /// ISO code: the app names the country in the person's language.
        public let country: String
        public let city: String?
    }

    public enum Family: String, Hashable, Sendable, CaseIterable {
        case phone, browser, desktop, commandLine, other

        /// Bitwarden's DeviceType, by number.
        init(bitwarden kind: Int) {
            self = switch kind {
            case 0, 1, 15: .phone
            case 2...5, 9...14, 17...20: .browser
            case 6...8, 16: .desktop
            case 23...25: .commandLine
            default: .other
            }
        }

        init(keyward platform: String?) {
            self = switch platform {
            case "ios", "android": .phone
            case "web", "extension": .browser
            case "macos", "windows", "linux": .desktop
            case "cli": .commandLine
            default: .other
            }
        }
    }

    public let id: String
    public let name: String?
    public let family: Family
    public let isCurrent: Bool
    public let began: Date?
    public let seen: Date?
    public var firstAddress: String?
    public var address: String?
    public var place: Place?

    static func date(_ value: JSON) -> Date? {
        guard let text = value.text else { return nil }
        return (try? Date(text, strategy: .iso8601.year().month().day().time(includingFractionalSeconds: true))) ?? (try? Date(text, strategy: .iso8601))
    }

    public enum Grouping: String, Sendable, CaseIterable { case place, address, device }

    public struct Group: Identifiable, Sendable {
        public enum Kind: Hashable, Sendable { case place(Place?), address(String?), device(Family) }
        public let id: Kind
        public let sessions: [Session]
    }

    /// Groups stand in the order of their first session, the unknown one last.
    public static func grouped(_ sessions: [Session], by grouping: Grouping) -> [Group] {
        var order: [Group.Kind] = [], found: [Group.Kind: [Session]] = [:]
        for session in sessions {
            let kind: Group.Kind = switch grouping {
            case .place: .place(session.place)
            case .address: .address(session.address)
            case .device: .device(session.family)
            }
            if found[kind] == nil { order.append(kind) }
            found[kind, default: []].append(session)
        }
        func unknown(_ kind: Group.Kind) -> Bool { [.place(nil), .address(nil), .device(.other)].contains(kind) }
        return (order.filter { !unknown($0) } + order.filter(unknown)).map { Group(id: $0, sessions: found[$0]!) }
    }
}
