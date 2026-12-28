import AppKit
import ImageIO
import Testing
import UniformTypeIdentifiers
@testable import SquadsMac

/// Invented images, drawn on the spot.
enum Drawing {
    static func png(_ width: Int, _ height: Int, noise: Bool = false) -> Data {
        encoded(image(width, height, noise: noise), as: .png)
    }

    /// Noise does not compress, which is what makes a file large.
    static func image(_ width: Int, _ height: Int, noise: Bool = false) -> CGImage {
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        if noise {
            var random = SystemRandomNumberGenerator()
            for i in bytes.indices { bytes[i] = i % 4 == 3 ? 255 : UInt8.random(in: 0...255, using: &random) }
        }
        let context = CGContext(
            data: &bytes, width: width, height: height, bitsPerComponent: 8, bytesPerRow: width * 4,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        )!
        return context.makeImage()!
    }

    static func encoded(
        _ image: CGImage, as type: UTType, frames: Int = 1, about: [CFString: Any] = [:]
    ) -> Data {
        let data = NSMutableData()
        let out = CGImageDestinationCreateWithData(data, type.identifier as CFString, frames, nil)!
        for _ in 0..<frames { CGImageDestinationAddImage(out, image, about as CFDictionary) }
        CGImageDestinationFinalize(out)
        return data as Data
    }

    static func about(_ data: Data) -> [CFString: Any] {
        let source = CGImageSourceCreateWithData(data as CFData, nil)!
        return CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
    }
}

@Suite("Outgoing images")
struct OutgoingTests {
    @Test("a small PNG goes out byte for byte")
    func keepsBytes() throws {
        let png = Drawing.png(30, 20)
        let packed = try OutgoingPicture.pack(png, within: 100_000)
        #expect(packed.data == png)
        #expect(packed.kind == "png")
    }

    @Test("what Teams does not take becomes a PNG")
    func convertsTIFF() throws {
        let packed = try OutgoingPicture.pack(
            Drawing.encoded(Drawing.image(30, 20), as: .tiff), within: 100_000
        )
        #expect(packed.kind == "png")
        #expect(Drawing.about(packed.data)[kCGImagePropertyPixelWidth] as? Int == 30)
    }

    @Test("an image over the limit is cut down under it")
    func shrinks() throws {
        let packed = try OutgoingPicture.pack(Drawing.png(1500, 1000, noise: true), within: 900_000)
        #expect(packed.kind == "jpg")
        #expect(packed.data.count <= 900_000)
    }

    /// What was clear in a PNG would turn black in a JPEG.
    @Test("transparency goes white")
    func whitens() throws {
        let heic = Drawing.encoded(Drawing.image(64, 64), as: .heic)
        let packed = try OutgoingPicture.pack(heic, within: 100_000)
        #expect(packed.kind == "jpg")
        let colour = try #require(NSBitmapImageRep(data: packed.data)?.colorAt(x: 30, y: 30))
        #expect(colour.redComponent > 0.95 && colour.blueComponent > 0.95)
    }

    @Test("a photo leaves without its location, and upright")
    func dropsLocation() throws {
        let photo = Drawing.encoded(Drawing.image(40, 20), as: .jpeg, about: [
            kCGImagePropertyOrientation: 6,
            kCGImagePropertyGPSDictionary: [
                kCGImagePropertyGPSLatitude: 12.5, kCGImagePropertyGPSLatitudeRef: "N",
            ],
        ])
        #expect(Drawing.about(photo)[kCGImagePropertyGPSDictionary] != nil)
        let sent = Drawing.about(try OutgoingPicture.pack(photo, within: 100_000).data)
        #expect(sent[kCGImagePropertyGPSDictionary] == nil)
        #expect(sent[kCGImagePropertyPixelWidth] as? Int == 20)
        #expect(sent[kCGImagePropertyPixelHeight] as? Int == 40)
    }

    @Test("a moving GIF is refused rather than sent as a still")
    func refusesLargeGIF() {
        let gif = Drawing.encoded(Drawing.image(60, 60, noise: true), as: .gif, frames: 3)
        #expect(throws: OutgoingPicture.Unsendable.self) { try OutgoingPicture.pack(gif, within: 500) }
    }

    @Test("a small image leaves its room to a large one")
    func sharesRoom() throws {
        let folder = URL.temporaryDirectory.appending(path: "pack-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        // More than half of what a message may weigh, and it cannot be cut down.
        let gif = Drawing.encoded(Drawing.image(1500, 1200, noise: true), as: .gif, frames: 2)
        try #require((OutgoingPicture.budget / 2 + 1..<OutgoingPicture.budget - 10_000).contains(gif.count))
        let paths = try OutgoingPicture.write([gif, Drawing.png(4, 4)], in: folder)
        #expect(paths.map { URL(filePath: $0).lastPathComponent } == ["1.gif", "2.png"])
        #expect(try Data(contentsOf: URL(filePath: paths[0])) == gif)
    }

    @Test("a file that an image would flatten or stop stays a file")
    func keepsFiles() throws {
        func load(_ data: Data, _ kind: String) throws -> Data? {
            let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).\(kind)")
            try data.write(to: file)
            defer { try? FileManager.default.removeItem(at: file) }
            return OutgoingPicture.Source.file(file).load()
        }
        #expect(try load(Drawing.png(4, 4), "png") != nil)
        #expect(try load(Drawing.encoded(Drawing.image(4, 4), as: .tiff, frames: 3), "tiff") == nil)
        #expect(try load(Drawing.png(4, 4), "psd") == nil)
        #expect(try load(Data(count: OutgoingPicture.budget + 1), "gif") == nil)
    }

    @Test("bytes that are not an image are not taken")
    func refusesNonsense() {
        #expect(OutgoingPicture(data: Data("hello".utf8)) == nil)
    }

    @Test("an image is taken off the pasteboard, unless words came with it")
    func readsPasteboard() throws {
        let board = NSPasteboard(name: .init("squads-test-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setData(Drawing.png(4, 4), forType: .png)
        #expect(OutgoingPicture.sources(on: board).count == 1)
        board.setString("a cell", forType: .string)
        #expect(OutgoingPicture.sources(on: board).isEmpty)

        // Finder puts the name beside the file, and the file still wins.
        let file = URL.temporaryDirectory.appending(path: "\(UUID().uuidString).png")
        try Drawing.png(4, 4).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        board.clearContents()
        board.writeObjects([file as NSURL])
        board.setString(file.lastPathComponent, forType: .string)
        #expect(OutgoingPicture.sources(on: board).count == 1)

        board.clearContents()
        board.writeObjects([URL(filePath: "/tmp/notes.txt") as NSURL])
        #expect(OutgoingPicture.sources(on: board).count == 1)
        board.clearContents()
        board.writeObjects([URL(filePath: "/tmp/", directoryHint: .isDirectory) as NSURL])
        #expect(OutgoingPicture.sources(on: board).isEmpty)
    }

    /// With no words to go by, any message of yours would match.
    @Test("an image alone is retired by a message with an image, and no other")
    func settles() throws {
        var entry = Pending(chat: "19:x@thread.v2", text: "", at: Date())
        entry.pictures = [try #require(OutgoingPicture(data: Drawing.png(4, 4)))]
        func message(_ html: String) -> Message {
            Message(id: "1893466931500", author: "Ada", authorMRI: "me", at: Date(),
                    blocks: HTMLText.render(html), mine: true)
        }
        let image = #"<p><img src="https://eu-api.asm.skype.com/v1/objects/0-a/views/imgo"></p>"#
        #expect(Conversation.settled([entry], by: [message("")]).isEmpty)
        #expect(Conversation.settled([entry], by: [message("<p>hi</p>" + image)]).isEmpty)
        #expect(Conversation.settled([entry], by: [message(image)]) == [entry.id])
        // The image sent just before it is not this one.
        entry.others = ["1893466931500"]
        #expect(Conversation.settled([entry], by: [message(image)]).isEmpty)
    }
}
