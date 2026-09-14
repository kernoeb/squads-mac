import Foundation
import Testing

@testable import SquadsMac

@Suite("Availability")
struct AvailabilityTests {
    @Test("every value Teams sends is read back")
    func readsTheWire() {
        for value in Availability.allCases {
            #expect(Availability.of(value.wire) == value)
        }
    }

    /// Teams has spelled these both ways over the years, and the app cannot
    /// pick which one the service sends today.
    @Test("case does not matter")
    func caseInsensitive() {
        #expect(Availability.of("available") == .available)
        #expect(Availability.of("DONOTDISTURB") == .doNotDisturb)
        #expect(Availability.of("berightback") == .beRightBack)
    }

    /// A value nobody has seen yet must draw a grey dot, not a green one and
    /// not a crash.
    @Test("anything unrecognised is unknown")
    func unrecognised() {
        #expect(Availability.of("") == .unknown)
        #expect(Availability.of("OutOfOffice") == .unknown)
        #expect(Availability.of("online") == .unknown)
    }

    @Test("the idle variants look like the state they went idle from")
    func idleShowsItsState() {
        #expect(Availability.availableIdle.colour == Availability.available.colour)
        #expect(Availability.busyIdle.colour == Availability.busy.colour)
        #expect(Availability.availableIdle.label == "Available")
        #expect(Availability.busyIdle.label == "Busy")
    }

    @Test("the four dots Teams draws")
    func fourColours() {
        let green = Availability.available.colour
        let red = Availability.busy.colour
        let amber = Availability.away.colour
        let grey = Availability.offline.colour

        #expect(Set([green, red, amber, grey]).count == 4)
        #expect(Availability.doNotDisturb.colour == red)
        #expect(Availability.beRightBack.colour == amber)
        #expect(Availability.unknown.colour == grey)
    }

    @Test("do not disturb is spelled out")
    func labels() {
        #expect(Availability.doNotDisturb.label == "Do not disturb")
        #expect(Availability.beRightBack.label == "Away")
        #expect(Availability.offline.label == "Offline")
    }
}

@Suite("Presences")
@MainActor
struct PresencesTests {
    private let events = Fixtures.lines("watch-events.ndjson").compactMap(StreamEvent.decode)

    @Test("the stream fills a slot per person")
    func fromTheStream() {
        let store = Presences()
        for event in events { store.apply(event) }

        #expect(store.slot(of: "33333333-3333-4333-8333-333333333333").availability == .away)
        #expect(store.slot(of: "66666666-6666-4666-8666-666666666666").availability == .offline)
        #expect(store.slot(of: "99999999-9999-4999-8999-999999999999").availability == .doNotDisturb)
    }

    /// No dot at all beats a grey one: nobody subscribed to is not offline.
    @Test("someone the stream never named has no state")
    func silentIsNotOffline() {
        let store = Presences()
        for event in events { store.apply(event) }

        #expect(store.slot(of: "bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb").availability == nil)
        #expect(store.slot(of: nil).availability == nil)
        #expect(store.slot(of: "").availability == nil)
    }

    @Test("the same person is always the same slot")
    func oneSlotEach() {
        let store = Presences()
        let id = "44444444-4444-4444-8444-444444444444"
        let slot = store.slot(of: id)

        for event in events { store.apply(event) }

        #expect(slot === store.slot(of: id))
        #expect(slot.availability == .available)
    }

    @Test("nothing but a presence event moves a dot")
    func ignoresEverythingElse() {
        let store = Presences()
        let id = "33333333-3333-4333-8333-333333333333"
        for event in events where !Self.isPresence(event) { store.apply(event) }

        #expect(store.slot(of: id).availability == nil)
    }

    /// A new sign-in can be a different account, watching a different set of
    /// people. Whatever the old one knew is not about them.
    @Test("signing out forgets everyone")
    func forgets() {
        let store = Presences()
        for event in events { store.apply(event) }
        let id = "33333333-3333-4333-8333-333333333333"
        #expect(store.slot(of: id).availability == .away)

        store.forget()

        #expect(store.slot(of: id).availability == nil)
    }

    private static func isPresence(_ event: StreamEvent) -> Bool {
        if case .presence = event { return true }
        return false
    }
}
