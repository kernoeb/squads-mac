import AppKit
import ImageIO
import SwiftUI

/// The custom emote images of the reactions on screen.
///
/// The same problem as a face, and solved the same way: an authenticated fetch
/// only the CLI can make, so each emote costs a process; kept on disk, with
/// "there is none" written down as firmly as the bytes, because an emote
/// deleted since someone reacted with it leaves its key on the message forever.
@MainActor
final class Emotes {
    static let shared = Emotes()

    enum State {
        case loading
        /// The tenant has no such emote. The name is then the answer.
        case missing
        case ready(NSImage)
    }

    /// One emote's image, and nothing else. Its own object so that one landing
    /// redraws one chip rather than every reaction in the conversation.
    @MainActor
    final class Slot: ObservableObject {
        @Published fileprivate(set) var state: State = .loading
    }

    private var slots: [String: Slot] = [:]

    /// Which object ids have been asked for, so a chip redrawn while its image
    /// is in flight does not start a second fetch.
    private var asked: Set<String> = []

    /// Custom emote keys this account has been seen using, most recent first.
    /// Teams serves no list of a tenant's emotes, so this is what the picker
    /// offers: the ones that have actually turned up on messages.
    private(set) var known: [String] = []

    /// In the user's cache directory, beside the faces. A tenant's emotes
    /// change about as often as its people do.
    private let folder = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)
        .first?
        .appending(path: "squads-mac-emotes")
        ?? FileManager.default.temporaryDirectory.appending(path: "squads-mac-emotes")

    /// Waiting their turn. Its own queue, so emotes cannot starve the faces or
    /// the inline pictures, nor they it.
    private var backlog = Backlog<String>(limit: atOnce)

    /// The same handful the faces and the pictures each use.
    private static let atOnce = 3

    /// This emote's slot, made on first ask. Making one starts nothing.
    func slot(of objectID: String) -> Slot {
        if let slot = slots[objectID] { return slot }
        let slot = Slot()
        slots[objectID] = slot
        return slot
    }

    /// Queues the fetch, unless the image is already here or on its way.
    func want(_ objectID: String) {
        guard asked.insert(objectID).inserted else { return }
        backlog.add(objectID)
        start()
    }

    private func start() {
        while let objectID = backlog.next() {
            Task { [weak self] in await self?.fetch(objectID) }
        }
    }

    private func fetch(_ objectID: String) async {
        let found = await Self.bytes(of: objectID, in: folder)
        slot(of: objectID).state = found.flatMap(Self.thumbnail).map(State.ready) ?? .missing
        backlog.finished()
        start()
    }

    /// The cached bytes, or nil when the tenant has no such emote. Off the main
    /// actor: this reads files and runs a process.
    private nonisolated static func bytes(of objectID: String, in folder: URL) async -> Data? {
        let image = folder.appending(path: "\(objectID).img")
        let blank = folder.appending(path: "\(objectID).none")

        if Cached.fresh(image, within: keepFor), let data = try? Data(contentsOf: image),
           !data.isEmpty {
            return data
        }
        if Cached.fresh(blank, within: keepFor) { return nil }

        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            _ = try await CLI.run(["emoji", "image", objectID, "--output", image.path])
        } catch let CLI.Failure.exited(code, _) where code == noEmote {
            // Written down, so no later redraw spends a process being told the
            // same thing.
            FileManager.default.createFile(atPath: blank.path, contents: nil)
            return nil
        } catch {
            // Anything else may be the network. Nothing is written down, so the
            // next launch tries again and this one draws the emote's name.
            return nil
        }
        return try? Data(contentsOf: image)
    }

    /// What `emoji image` exits with when the tenant has no such emote.
    private nonisolated static let noEmote: Int32 = 3

    private nonisolated static let keepFor: TimeInterval = 7 * 24 * 60 * 60

    /// A frame small enough to hold in memory. Teams serves these at 150 by
    /// 150 and animated; a chip is 15 points wide and shows the first frame.
    private nonisolated static func thumbnail(_ data: Data) -> NSImage? {
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: side,
        ]
        guard
            let source = CGImageSourceCreateWithData(data as CFData, nil),
            let small = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
        else { return nil }
        return NSImage(cgImage: small, size: NSSize(width: small.width, height: small.height))
    }

    /// Room for the largest chip drawn, on a Retina screen.
    private nonisolated static let side = 48
}

extension Emotes {
    /// Notes the custom emote keys seen on a message. Cheap enough to call for
    /// every reaction parsed: it does nothing for keys already known.
    func remember(_ keys: [String]) {
        let next = Self.remembered(known, seeing: keys, keep: Self.keep)
        guard next != known else { return }
        known = next
        let list = known
        let file = Self.ledger
        // Written off the main actor: the picker already has the new key.
        Task.detached(priority: .background) {
            try? JSONEncoder().encode(list).write(to: file)
        }
    }

    /// Reads what earlier sessions saw, so the picker opens with them. Called
    /// once at startup.
    func recall() {
        guard known.isEmpty, let data = try? Data(contentsOf: Self.ledger) else { return }
        known = (try? JSONDecoder().decode([String].self, from: data)) ?? []
    }

    /// The list after seeing these keys, most recently seen first. Built-ins
    /// are not emotes and never join it.
    nonisolated static func remembered(
        _ known: [String], seeing keys: [String], keep: Int
    ) -> [String] {
        let fresh = keys.filter { Emote.objectID(of: $0) != nil && !known.contains($0) }
        guard !fresh.isEmpty else { return known }
        var seen = Set<String>()
        return (fresh + known).filter { seen.insert($0).inserted }.prefix(keep).map { $0 }
    }

    /// How many to keep. A picker is a row or two, not a catalogue.
    private static let keep = 24

    private nonisolated static let ledger = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)
        .first?
        .appending(path: "squads-mac-emotes-seen.json")
        ?? FileManager.default.temporaryDirectory.appending(path: "squads-mac-emotes-seen.json")
}
