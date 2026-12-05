import Foundation
import Testing

@testable import SquadsMac

@Suite("Notifications")
struct NotifierTests {
    private let launched = Date(timeIntervalSince1970: 1_000)
    private let me = "8:orgid:me"

    private func post(
        _ id: String = "1",
        chat: String = "19:room",
        from: String = "Alice",
        mri: String = "8:orgid:alice",
        at: TimeInterval = 1_010,
        text: String = "hello",
        html: String = ""
    ) -> StreamEvent.Post {
        StreamEvent.Post(
            chat: chat,
            id: id,
            from: from,
            fromMRI: mri,
            at: Date(timeIntervalSince1970: at),
            text: text,
            html: html
        )
    }

    private func chat(_ id: String, title: String, members: Int) -> Chat {
        Chat(id: id, title: title, members: members, kind: "chat", unread: false)
    }

    // MARK: - What earns a banner

    @Test("a message from someone else while you are elsewhere")
    func interrupts() {
        #expect(
            Notifier.worth(
                post(), me: me, open: "19:other", active: true, muted: false, since: launched
            )
        )
    }

    @Test("your own message, sent from your phone, says nothing here")
    func staysQuietForYourself() {
        #expect(
            !Notifier.worth(
                post(mri: me), me: me, open: nil, active: false, muted: false, since: launched
            )
        )
    }

    @Test("the chat you are reading needs no banner")
    func staysQuietForTheOpenChat() {
        #expect(
            !Notifier.worth(
                post(), me: me, open: "19:room", active: true, muted: false, since: launched
            )
        )
    }

    @Test("the same chat behind another app still earns one")
    func speaksWhenTheAppIsBehind() {
        #expect(
            Notifier.worth(
                post(), me: me, open: "19:room", active: false, muted: false, since: launched
            )
        )
    }

    @Test("the backlog a reconnect replays is not news")
    func ignoresTheBacklog() {
        #expect(
            !Notifier.worth(
                post(at: 900), me: me, open: nil, active: false, muted: false, since: launched
            )
        )
    }

    @Test("muted means muted")
    func muted() {
        #expect(
            !Notifier.worth(
                post(), me: me, open: nil, active: false, muted: true, since: launched
            )
        )
    }

    // MARK: - Whose message it is

    private func mention(_ name: String) -> String {
        #"<span itemtype="http://schema.skype.com/Mention" itemscope="" itemid="0">"# + name
            + "</span>"
    }

    @Test("a direct chat always concerns you")
    func directAlwaysCounts() {
        #expect(
            Notifier.concerns(
                post(), chat: chat("19:room", title: "Alice", members: 2),
                named: "Élise Varden", quietly: true
            )
        )
    }

    @Test("a one-to-one chat with a Teams app added is still direct")
    func directWithAppsCounts() {
        let id = "19:00000000-0000-0000-0000-00000000000a_00000000-0000-0000-0000-00000000000b@unq.gbl.spaces"
        #expect(
            Notifier.concerns(
                post(), chat: chat(id, title: "Alice", members: 4),
                named: "Élise Varden", quietly: true
            )
        )
    }

    @Test("a group talking among itself does not")
    func groupChatterDoesNot() {
        #expect(
            !Notifier.concerns(
                post(), chat: chat("19:room", title: "Support IT", members: 40),
                named: "Élise Varden", quietly: true
            )
        )
    }

    @Test("a group that names you does")
    func groupMentionCounts() {
        let named = post(html: "<p>\(mention("Élise Varden")) tu peux regarder ?</p>")

        #expect(
            Notifier.concerns(
                named, chat: chat("19:room", title: "Support IT", members: 40),
                named: "Élise Varden", quietly: true
            )
        )
    }

    @Test("half your name is still your name: Teams splits one in two")
    func halfANameCounts() {
        #expect(Notifier.names("Élise Varden", in: mention("Élise"), or: ""))
    }

    @Test("someone else being named is not you being named")
    func anotherNameDoesNot() {
        #expect(!Notifier.names("Élise Varden", in: mention("Dev Halloran"), or: ""))
    }

    @Test("a quoted mention named you then, not now")
    func quotedMentionDoesNot() {
        let html = #"<blockquote itemtype="http://schema.skype.com/Reply">"#
            + "<p>\(mention("Élise Varden")) tu peux regarder ?</p></blockquote>"
            + "<p>c'est fait</p>"

        #expect(!Notifier.names("Élise Varden", in: html, or: ""))
    }

    @Test("a name typed by hand, from a CLI too old to carry the HTML")
    func plainAtCounts() {
        #expect(Notifier.names("Élise Varden", in: "", or: "@elise tu peux regarder ?"))
    }

    @Test("turning the rule off lets every group through, the way Teams does")
    func groupsCanBeLoud() {
        #expect(
            Notifier.concerns(
                post(), chat: chat("19:room", title: "Support IT", members: 40),
                named: "Élise Varden", quietly: false
            )
        )
    }

    @Test("a name `users me` never gave does not silence every group for good")
    func namelessStillCounts() {
        #expect(
            Notifier.concerns(
                post(), chat: chat("19:room", title: "Support IT", members: 40),
                named: "", quietly: true
            )
        )
    }

    @Test("a channel post rings only when it names you, even with groups loud")
    func channelNeedsAMention() {
        let channel = "19:00000000000000000000000000000c4a@thread.tacv2"
        #expect(
            !Notifier.concerns(
                post(chat: channel), chat: nil, named: "Élise Varden", quietly: false
            )
        )
        let named = post(chat: channel, html: "<p>\(mention("Élise Varden")) tu peux regarder ?</p>")
        #expect(Notifier.concerns(named, chat: nil, named: "Élise Varden", quietly: false))
    }

    @Test("a chat the list has never heard of is not silenced by mistake")
    func unknownChatCounts() {
        #expect(Notifier.concerns(post(), chat: nil, named: "Élise Varden", quietly: true))
    }

    // MARK: - What it says

    @Test("a direct chat names the sender and nothing else")
    func namesTheSender() {
        let nudge = Notifier.nudge(
            from: post(), in: [chat("19:room", title: "Alice", members: 2)], hidingText: false
        )

        #expect(nudge?.who == "Alice")
        #expect(nudge?.group == nil)
        #expect(nudge?.body == "hello")
    }

    @Test("a one-to-one chat with a Teams app added names no group")
    func directWithAppsNamesNoGroup() {
        let id = "19:00000000-0000-0000-0000-00000000000a_00000000-0000-0000-0000-00000000000b@unq.gbl.spaces"
        let nudge = Notifier.nudge(
            from: post(chat: id), in: [chat(id, title: "Alice", members: 4)], hidingText: false
        )

        #expect(nudge?.group == nil)
    }

    @Test("a group names itself as well, so you know where it landed")
    func namesTheGroup() {
        let nudge = Notifier.nudge(
            from: post(), in: [chat("19:room", title: "Data squad", members: 9)], hidingText: false
        )

        #expect(nudge?.group == "Data squad")
    }

    @Test("hiding the text keeps the name and drops the words")
    func hidesTheText() {
        let nudge = Notifier.nudge(from: post(text: "the password is"), in: [], hidingText: true)

        #expect(nudge?.who == "Alice")
        #expect(nudge?.body == "New message")
    }

    @Test("a notice from Teams itself, with no author and no words, is dropped")
    func dropsTheNotices() {
        #expect(Notifier.nudge(from: post(from: "", text: ""), in: [], hidingText: false) == nil)
    }

    @Test("a message with only a picture in it says so")
    func namesAPicture() {
        let html = #"<div><img itemtype="http://schema.skype.com/AMSImage" "#
            + #"src="https://eu-api.asm.skype.com/v1/objects/0-x/views/imgo"></div>"#

        #expect(Notifier.summary(of: HTMLText.render(html)) == "Sent a picture")
    }

    @Test("a reply is summarised by the answer, not by what it answers")
    func leavesTheQuoteOut() {
        let html = #"<blockquote itemtype="http://schema.skype.com/Reply">"#
            + #"<span itemtype="http://schema.skype.com/Person">Bob</span>"#
            + "<p>the old question</p></blockquote><p>the new answer</p>"

        #expect(Notifier.summary(of: HTMLText.render(html)) == "the new answer")
    }

    @Test("a message wrapped over several lines is one line in a banner")
    func foldsToOneLine() {
        #expect(Notifier.summary(of: HTMLText.plain("first\nsecond")) == "first second")
    }

    // MARK: - The stack and the badge

    @Test("the badge counts the chats with something in them")
    func countsUnreadChats() {
        var rows = [chat("a", title: "a", members: 2), chat("b", title: "b", members: 2)]
        rows[0].unread = true

        #expect(Notifier.badge(for: rows) == "1")
    }

    @Test("no unread chat draws no badge at all, rather than a nought")
    func noBadgeWhenRead() {
        #expect(Notifier.badge(for: [chat("a", title: "a", members: 2)]) == nil)
    }

    @Test("a burst keeps the newest few, not the first few")
    func keepsTheNewest() {
        let nudges = (1...5).map {
            Nudge(id: "\($0)", chat: "c", who: "Alice", group: nil, key: "k", body: "b")
        }

        #expect(Notifier.kept(nudges, limit: 3).map(\.id) == ["3", "4", "5"])
    }

    @Test("a burst of messages does not push out a meeting reminder")
    func keepsTheReminder() {
        let reminder = Nudge(id: "m", chat: nil, who: "Standup", group: nil, key: "", body: "b")
        let nudges = [reminder] + (1...3).map {
            Nudge(id: "\($0)", chat: "c", who: "Alice", group: nil, key: "k", body: "b")
        }

        #expect(Notifier.kept(nudges, limit: 3).map(\.id) == ["m", "2", "3"])
    }

    // MARK: - Where the banner goes

    @Test("the stack grows downwards from the top right corner")
    func stacksFromTheCorner() {
        let screen = CGRect(x: 0, y: 0, width: 1_920, height: 1_080)

        let one = Banner.frame(in: screen, for: 1)
        let three = Banner.frame(in: screen, for: 3)

        #expect(one.maxX == three.maxX)
        #expect(one.maxY == three.maxY)
        #expect(three.height > one.height)
    }

    @Test("a second screen's own corner, not the first one's")
    func followsTheScreen() {
        let second = CGRect(x: 1_920, y: 0, width: 1_920, height: 1_080)

        #expect(Banner.frame(in: second, for: 1).minX > 1_920)
    }

    @Test("the display you chose, by name")
    func picksTheChosenScreen() {
        #expect(Banner.chosen("Studio Display", among: ["Built-in", "Studio Display"]) == 1)
    }

    @Test("a display that has been unplugged falls back to the main one")
    func fallsBackToTheMainScreen() {
        #expect(Banner.chosen("Studio Display", among: ["Built-in"]) == 0)
        #expect(Banner.chosen(nil, among: ["Built-in", "Studio Display"]) == 0)
    }
}
