import Foundation
import Testing

@testable import SquadsMac

@Suite("Images shared as files")
struct FilePictureTests {
    private let chat = "19:00000000-0000-0000-0000-000000000001_00000000-0000-0000-0000-000000000002@unq.gbl.spaces"

    private func file(_ name: String, kind: String, source: String) -> SquadsMac.Attachment {
        SquadsMac.Attachment(id: "00000000-0000-0000-0000-0000000000aa", name: name, kind: kind, source: source)
    }

    private let url = "https://example-my.sharepoint.com/personal/jane_example_com/Documents/Microsoft%20Teams%20Chat%20Files/screen.png"

    @Test func anImageBecomesAPicture() throws {
        let picture = try #require(Picture(file: file("screen.png", kind: "PNG", source: url), in: chat))
        #expect(picture.chat == chat)
        #expect(picture.alt == "screen.png")
        #expect(picture.key.hasPrefix("file-"))
        // Only Teams' views have a bigger size; a file is already full size.
        #expect(picture.full == picture)
    }

    @Test func aDocumentStaysAChip() {
        #expect(Picture(file: file("notes.pdf", kind: "pdf", source: url), in: chat) == nil)
    }

    @Test func anImageWithNoURLStaysAChip() {
        let bare = file("screen.png", kind: "png", source: "00000000-0000-0000-0000-0000000000aa")
        #expect(Picture(file: bare, in: chat) == nil)
    }

    @Test func noChatNoPicture() {
        #expect(Picture(file: file("screen.png", kind: "png", source: url), in: "") == nil)
    }
}
