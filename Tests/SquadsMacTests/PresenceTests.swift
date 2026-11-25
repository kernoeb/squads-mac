import Combine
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

    /// `users presence` prints a label for people where the stream sends the
    /// wire value.
    @Test("the label the presence command prints reads as the same state")
    func readsTheLabel() {
        #expect(Availability.of(Presences.wire("🟢 Available")) == .available)
        #expect(Availability.of(Presences.wire("🔴 Do Not Disturb")) == .doNotDisturb)
        #expect(Availability.of(Presences.wire("🟡 Be Right Back")) == .beRightBack)
        #expect(Availability.of(Presences.wire("⚫ Offline")) == .offline)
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
        #expect(store.slot(of: "88888888-8888-4888-8888-888888888888").availability == .busy)
        #expect(store.slot(of: "99999999-9999-4999-8999-999999999999").availability == .doNotDisturb)
        #expect(store.slot(of: "aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa").availability == .unknown)
    }

    /// The connect burst repeats everyone's state. Writing an unchanged one
    /// back redraws the row, and a redraw lays the whole list out.
    @Test("the same state twice is published once")
    func repeatsAreQuiet() {
        let store = Presences()
        let id = "44444444-4444-4444-8444-444444444444"
        let slot = store.slot(of: id)
        var published = 0
        let watch = slot.objectWillChange.sink { _ in published += 1 }

        store.apply(.presence(user: id, availability: "Available"))
        store.apply(.presence(user: id, availability: "Available"))
        store.apply(.presence(user: id, availability: "Busy"))

        withExtendedLifetime(watch) {}
        #expect(published == 2)
        #expect(slot.availability == .busy)
    }

    /// A line that arrived without its availability field is not Teams saying
    /// the person is unknown.
    @Test("a line with no availability leaves the dot alone")
    func emptyIsIgnored() {
        let store = Presences()
        let id = "44444444-4444-4444-8444-444444444444"
        store.apply(.presence(user: id, availability: "Busy"))
        store.apply(.presence(user: id, availability: ""))

        #expect(store.slot(of: id).availability == .busy)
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

    /// The fetch can land after the socket has connected, and what the stream
    /// said is the newer of the two.
    @Test("a fetch fills a dot but never overwrites the stream")
    func fetchDefersToTheStream() {
        let store = Presences()
        for event in events { store.apply(event) }
        let heard = "33333333-3333-4333-8333-333333333333"
        let silent = "abababab-abab-4bab-8bab-abababababab"

        store.fill([
            .init(id: heard, availability: "🟢 Available"),
            .init(id: silent, availability: "🔴 Busy"),
        ])

        #expect(store.slot(of: heard).availability == .away)
        #expect(store.slot(of: silent).availability == .busy)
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
