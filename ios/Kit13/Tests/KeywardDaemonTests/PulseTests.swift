import Combine
import Foundation
import KeywardPlugins
import SwiftUI
import Testing

/// Observation of our own (`Shims/Registrar`): the views are told of every change of what was read, and of nothing else.
@Suite @MainActor struct PulseTests {
    @Observable final class Room {
        var door = "open"
        var window = "shut"
        var lamp = "dark"
        var hasLamp = false
        var steps = 0
        var guest: Guest? = Guest()
        var isLocked: Bool { door == "locked" }
        var whole: String { door + window + lamp }

        /// Looked at without a reading.
        func truth(_ path: KeyPath<Room, String>) -> String {
            switch path {
            case \.door: _door
            case \.window: _window
            case \.lamp: _lamp
            default: _door + _window + _lamp
            }
        }
    }

    @Observable final class Guest: @unchecked Sendable { var name = "Anna" }

    /// How often the views are told while `work` runs: all of it on the main thread at one go, so no other test comes between.
    private func beats(_ work: () -> Void) -> Int {
        var count = 0
        let ears = Pulse.shared.objectWillChange.sink { count += 1 }
        defer { ears.cancel() }
        work()
        return count
    }

    @Test func whatNobodyReadsIsNotTold() {
        let room = Room()
        _ = room.door
        #expect(beats { for at in 1...100 { room.steps = at } } == 0)
    }

    @Test func everyChangeAfterAReadingIsTold() {
        let room = Room()
        for word in ["locked", "open", "locked"] {
            _ = room.door
            #expect(beats { room.door = word } == 1)
        }
    }

    /// Told once, all are to be drawn already.
    @Test func changesInARowAreToldOnce() {
        let room = Room()
        _ = room.steps
        #expect(beats { for at in 1...100 { room.steps = at } } == 1)
        _ = room.steps
        #expect(beats { room.steps = 0 } == 1)
    }

    /// A lock is read through a computed property, and objects through other objects.
    @Test func aReadingThroughSomethingElseCounts() throws {
        let room = Room(), guest = try #require(room.guest)
        #expect(!room.isLocked)
        #expect(beats { room.door = "locked" } == 1)
        #expect(room.isLocked)
        _ = room.guest?.name
        #expect(beats { guest.name = "Ben" } == 1)
        #expect(beats { room.guest = nil } == 1)
    }

    /// One object of a kind says nothing of another.
    @Test func eachObjectIsReadForItself() {
        let read = Room(), unread = Room()
        _ = read.door
        #expect(beats { unread.door = "locked" } == 0)
        #expect(beats { read.door = "locked" } == 1)
    }

    /// The new value is there by the time the views are drawn again: they are told before it, and draw later.
    @Test func aReaderInTheMiddleOfAChangeIsToldOfTheNext() {
        let room = Room()
        _ = room.door
        var seen = ""
        let ears = Pulse.shared.objectWillChange.sink { seen = room.door }
        room.door = "locked"
        ears.cancel()
        #expect(seen == "open")
        #expect(beats { room.door = "open" } == 1)
    }

    @Test func aChangeOffTheMainThreadIsToldOnIt() async {
        let guest = Guest()
        _ = guest.name
        await withCheckedContinuation { done in
            var ears: AnyCancellable?
            ears = Pulse.shared.objectWillChange.first().sink {
                #expect(Thread.isMainThread)
                ears?.cancel()
                done.resume()
            }
            Thread.detachNewThread { guest.name = "Ben" }
        }
    }

    @Test func followingGoesOnWithoutTheViews() {
        let room = Room()
        nonisolated(unsafe) var told = 0
        withObservationTracking { _ = room.door } onChange: { told += 1 }
        room.steps = 1
        #expect(told == 0)
        room.door = "locked"
        room.door = "open"
        #expect(told == 1)
    }

    // MARK: No view is left with an old state

    /// A view as SwiftUI keeps one: it hears the pulse from before its first drawing, is then to be drawn, and reads as it is drawn.
    private final class Screen {
        let reads: [KeyPath<Room, String>]
        let room: Room
        private(set) var shows: [String] = []
        private(set) var isDue = true
        private var ears: AnyCancellable?

        init(_ room: Room, _ reads: [KeyPath<Room, String>]) {
            (self.room, self.reads) = (room, reads)
            ears = Pulse.shared.objectWillChange.sink { [unowned self] in isDue = true }
        }

        /// `between` is what happens in the middle of the drawing.
        func draw(_ between: () -> Void = {}) {
            isDue = false
            shows = reads.map { path in
                defer { between() }
                return room[keyPath: path]
            }
        }

        var isTrue: Bool { isDue || shows == reads.map { path in room.truth(path) } }
    }

    @Test func aViewIsDrawnAgainOrTrueWhateverTheOrder() {
        var dice = Dice(seed: 13)
        let paths: [KeyPath<Room, String>] = [\.door, \.window, \.lamp, \.whole]
        for _ in 0..<300 {
            let room = Room()
            var screens: [Screen] = [], count = 0
            func change() {
                count += 1
                switch Int.random(in: 0..<3, using: &dice) {
                case 0: room.door = "\(count)"
                case 1: room.window = "\(count)"
                default: room.lamp = "\(count)"
                }
            }
            for _ in 0..<60 {
                switch Int.random(in: 0..<10, using: &dice) {
                // One comes later than the others.
                case 0: screens.append(Screen(room, paths.shuffled(using: &dice).prefix(Int.random(in: 1...3, using: &dice)).map { $0 }))
                case 1: if !screens.isEmpty { screens.remove(at: Int.random(in: 0..<screens.count, using: &dice)) }
                case 2...4: change()
                // Not all are drawn at once.
                case 5...7: screens.filter(\.isDue).randomElement(using: &dice)?.draw()
                default: screens.filter(\.isDue).randomElement(using: &dice)?.draw { if Bool.random(using: &dice) { change() } }
                }
                let stale = screens.filter { !$0.isTrue }
                #expect(stale.isEmpty)
            }
        }
    }

    private struct Dice: RandomNumberGenerator {
        var state: UInt64
        init(seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return state ^ (state >> 29)
        }
    }

    /// SwiftUI itself, without a window: two views of different properties, one that comes later, a change while drawing, and a lock.
    @Test func swiftUIShowsWhatIsThere() {
        let room = Room(), said = Said()
        let host = NSHostingView(rootView: House(room: room, said: said))
        host.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
        func settle() { for _ in 0..<5 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
        settle()
        #expect(said.words == ["door": "open", "window": "shut"])
        room.window = "ajar"
        settle()
        #expect(said.words == ["door": "open", "window": "ajar"])
        room.door = "a"
        room.door = "b"
        settle()
        #expect(said.words["door"] == "b")
        // The lamp comes only now, and turns the window as it comes.
        room.hasLamp = true
        settle()
        #expect(said.words == ["door": "b", "window": "turned by the lamp", "lamp": "dark"])
        room.lamp = "lit"
        settle()
        #expect(said.words["lamp"] == "lit")
        room.door = "locked"
        settle()
        #expect(said.words["house"] == "locked")
        // Whatever SwiftUI does on its way there, nothing of the open house is left to be drawn.
        let drawn = said.drawnAfterLock
        room.window = "a secret"
        room.lamp = "a secret"
        settle()
        #expect(said.drawnAfterLock == drawn)
        #expect(!said.words.values.contains("a secret"))
    }

    /// SwiftUI is told in the middle of its drawing, by the very view that has just read it: neither this change nor the next may be lost.
    @Test func swiftUIHearsAChangeMadeWhileItDraws() {
        for reader in ["door", "window"] {
            let room = Room(), said = Said()
            let host = NSHostingView(rootView: House(room: room, said: said))
            host.frame = CGRect(x: 0, y: 0, width: 200, height: 200)
            func settle() { for _ in 0..<5 { host.layoutSubtreeIfNeeded(); RunLoop.main.run(until: Date().addingTimeInterval(0.01)) } }
            settle()
            said.midway = (reader, { room.door = "midway"; room.window = "midway" })
            room.door = "drawn"
            settle()
            #expect(said.midway == nil)
            #expect(said.words == ["door": "midway", "window": "midway"])
            room.window = "after"
            settle()
            #expect(said.words == ["door": "midway", "window": "after"])
            room.door = "after"
            settle()
            #expect(said.words == ["door": "after", "window": "after"])
        }
    }

    private final class Said {
        var words: [String: String] = [:], drawnAfterLock = 0
        /// Done once, in the drawing of the part of that name, after it has read.
        var midway: (name: String, change: () -> Void)?
    }

    private struct House: View {
        let room: Room, said: Said
        @ObservedObject private var pulse = Pulse.shared

        init(room: Room, said: Said) { (self.room, self.said) = (room, said) }

        var body: some View {
            if room.isLocked { note("house", "locked") } else {
                VStack {
                    Part(room: room, said: said, name: "door", path: \.door)
                    Part(room: room, said: said, name: "window", path: \.window)
                    if room.hasLamp { Part(room: room, said: said, name: "lamp", path: \.lamp).onAppear { room.window = "turned by the lamp" } }
                }
            }
        }

        private func note(_ name: String, _ word: String) -> Text {
            said.words[name] = word
            return Text(verbatim: word)
        }
    }

    private struct Part: View {
        let room: Room, said: Said, name: String, path: KeyPath<Room, String>
        @ObservedObject private var pulse = Pulse.shared

        init(room: Room, said: Said, name: String, path: KeyPath<Room, String>) { (self.room, self.said, self.name, self.path) = (room, said, name, path) }

        var body: some View {
            if said.words["house"] != nil { said.drawnAfterLock += 1 }
            let word = room[keyPath: path]
            said.words[name] = word
            if let midway = said.midway, midway.name == name {
                said.midway = nil
                midway.change()
            }
            return Text(verbatim: word)
        }
    }
}
