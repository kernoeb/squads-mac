import AppKit
import ImageIO
import UniformTypeIdentifiers

/// An image waiting in the message box, or on its way out with the message.
struct OutgoingPicture: Identifiable, Hashable {
    let id = UUID()
    /// The bytes as they came. They are only cut down when the message goes,
    /// because how much each may weigh depends on how many there are.
    let data: Data
    let image: NSImage

    /// Nil for bytes that are not an image this Mac can read.
    init?(data: Data) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              CGImageSourceGetCount(source) > 0,
              let image = NSImage(data: data), image.size.width > 0, image.size.height > 0
        else { return nil }
        self.data = data
        self.image = image
    }

    static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    func hash(into hasher: inout Hasher) { hasher.combine(id) }

    /// Its place in the message. The CLI knows it by number, given on the way
    /// out. The size holds its room while the real one is being fetched.
    var tag: String {
        let size = image.size
        return "<img src=\"cid:\(id.uuidString)\" width=\"\(Int(size.width.rounded(.up)))\""
            + " height=\"\(Int(size.height.rounded(.up)))\">"
    }

    /// The HTML with each image called by its place in the list, from 1.
    static func numbered(_ html: String, _ pictures: [OutgoingPicture]) -> String {
        pictures.enumerated().reduce(html) { html, picture in
            html.replacingOccurrences(
                of: "cid:\(picture.element.id.uuidString)", with: "cid:\(picture.offset + 1)"
            )
        }
    }

    /// As many as one message takes, the same as squads-app.
    static let most = 4
}

// MARK: Where they come from

extension OutgoingPicture {
    enum Source: Sendable {
        case file(URL)
        case bytes(Data)

        /// What people send to be looked at. A PSD, a RAW photo or a scan of many
        /// pages is an image too, but flattening it would lose what it is for.
        private static let shown = [UTType.png, .jpeg, .gif, .heic, .heif, .webP, .bmp]
            + [UTType("public.avif")].compactMap { $0 }

        /// Nil for a file that goes beside the words rather than in them.
        func load() -> Data? {
            switch self {
            case .bytes(let data): return data
            case .file(let url):
                guard let type = UTType(filenameExtension: url.pathExtension), Self.shown.contains(type),
                      let data = try? Data(contentsOf: url)
                else { return nil }
                // Cutting these down would stop them moving. As a file they still do.
                if type == .gif, data.count > OutgoingPicture.budget { return nil }
                if type == .webP, let source = CGImageSourceCreateWithData(data as CFData, nil),
                   CGImageSourceGetCount(source) > 1 { return nil }
                return data
            }
        }
    }

    private static let raw: [NSPasteboard.PasteboardType] = [
        .init(UTType.gif.identifier), .png, .init(UTType.jpeg.identifier), .tiff,
    ]

    /// A folder is not a file Teams can take.
    private static func files(on board: NSPasteboard) -> [URL] {
        let urls = board.readObjects(forClasses: [NSURL.self], options: [.urlReadingFileURLsOnly: true])
        return (urls as? [URL] ?? []).filter { !$0.hasDirectoryPath }
    }

    /// Whether a paste or a drop is files or an image. A copy from Word or Excel carries a
    /// drawing of its words beside them, and there the words are what is meant.
    static func isHeld(by board: NSPasteboard) -> Bool {
        if !files(on: board).isEmpty { return true }
        return board.availableType(from: [.string]) == nil && board.availableType(from: raw) != nil
    }

    static func sources(on board: NSPasteboard) -> [Source] {
        guard isHeld(by: board) else { return [] }
        let urls = files(on: board)
        if !urls.isEmpty { return urls.map(Source.file) }
        return raw.lazy.compactMap { board.data(forType: $0) }.first.map { [.bytes($0)] } ?? []
    }
}

// MARK: What goes out

extension OutgoingPicture {
    struct Unsendable: LocalizedError {
        let errorDescription: String?
    }

    /// The images of one message together. Graph takes 4 MB a picture, says
    /// nothing of the whole, and base64 adds a third: 3 MB stays under both.
    static let budget = 3_000_000

    /// Writes the images where the CLI can read them, each small enough to go.
    /// The smallest first: what they leave unused is room for the larger ones.
    static func write(_ pictures: [Data], in folder: URL) throws -> [String] {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var paths = pictures.map { _ in "" }
        var room = budget
        let order = pictures.indices.sorted { pictures[$0].count < pictures[$1].count }
        for (done, index) in order.enumerated() {
            let packed = try pack(pictures[index], within: room / (order.count - done))
            room -= packed.data.count
            let file = folder.appending(path: "\(index + 1).\(packed.kind)")
            try packed.data.write(to: file)
            paths[index] = file.path
        }
        return paths
    }

    /// The bytes untouched when Teams takes them as they are, or the same
    /// picture in a format and a size it does take.
    static func pack(_ data: Data, within limit: Int) throws -> (data: Data, kind: String) {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let type = CGImageSourceGetType(source).flatMap({ UTType($0 as String) })
        else { throw Unsendable(errorDescription: "This image cannot be read.") }
        let kinds: [UTType: String] = [.png: "png", .jpeg: "jpg", .gif: "gif"]
        let about = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] ?? [:]
        // A photo says where it was taken, and may lie on its side.
        let clean = about[kCGImagePropertyGPSDictionary] == nil
            && (about[kCGImagePropertyOrientation] as? Int ?? 1) == 1
        if let kind = kinds[type], clean, data.count <= limit { return (data, kind) }
        if type == .gif, CGImageSourceGetCount(source) > 1 {
            throw Unsendable(errorDescription: "This GIF is too large to send.")
        }

        let edge = max(
            about[kCGImagePropertyPixelWidth] as? Int ?? 0,
            about[kCGImagePropertyPixelHeight] as? Int ?? 0
        )
        // A screenshot stays sharp as a PNG when there is room for one.
        if type != .jpeg, type != .heic, type != .heif, let image = drawn(source, edge: edge),
           let png = encoded(image, as: .png), png.count <= limit {
            return (png, "png")
        }
        for size in [2560, 1920, 1280, 800] where size <= edge || size == 2560 {
            if let image = drawn(source, edge: min(size, edge)), let flat = onWhite(image),
               let jpeg = encoded(flat, as: .jpeg), jpeg.count <= limit {
                return (jpeg, "jpg")
            }
        }
        throw Unsendable(errorDescription: "This image is too large to send.")
    }

    /// Upright, and no longer than `edge` on its long side.
    private static func drawn(_ source: CGImageSource, edge: Int) -> CGImage? {
        CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: edge,
        ] as CFDictionary)
    }

    /// JPEG has no transparency, and what was clear would come out black.
    private static func onWhite(_ image: CGImage) -> CGImage? {
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        guard let context = CGContext(
            data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpace(name: CGColorSpace.sRGB)!,
            bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue
        ) else { return nil }
        context.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        context.fill(all)
        context.draw(image, in: all)
        return context.makeImage()
    }

    private static func encoded(_ image: CGImage, as type: UTType) -> Data? {
        let data = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(data, type.identifier as CFString, 1, nil)
        else { return nil }
        CGImageDestinationAddImage(
            out, image, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary
        )
        return CGImageDestinationFinalize(out) ? data as Data : nil
    }
}
