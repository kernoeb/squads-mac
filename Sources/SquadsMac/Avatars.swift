import AppKit
import ImageIO
import SwiftUI

/// The profile photos of the people on screen.
///
/// Graph needs an authenticated fetch, which only the CLI can do, so each face
/// costs a process. Most people never set a photo, so "there is none" is
/// remembered on disk as firmly as the bytes are: without that, every launch
/// would spawn a process per person to be told nothing again.
@MainActor
final class Avatars {
    static let shared = Avatars()

    enum State {
        case loading
        /// Nobody set a photo. Not a failure: the initials are the answer.
        case missing
        case ready(NSImage)
    }

    /// One person's photo, and nothing else.
    ///
    /// Its own object so that a face landing redraws that face. A single store
    /// publishes to every face on screen, which costs a redraw per face for
    /// every photo that lands.
    @MainActor
    final class Slot: ObservableObject {
        @Published fileprivate(set) var state: State = .loading

        fileprivate init(_ state: State = .loading) { self.state = state }
    }

    private var slots: [String: Slot] = [:]

    /// Stands in for a bot and for a sender nobody named. It never changes, so
    /// a face drawn from it is drawn once.
    private let nobody = Slot(.missing)

    /// Who has been asked for. A slot exists as soon as a face is built, which
    /// is before it appears, so this is what says a fetch is already under way.
    private var asked: Set<String> = []

    /// In the user's cache directory rather than the temp one. A face changes
    /// once in a career, and re-fetching the lot after every reboot is a
    /// process per person for nothing.
    private let folder = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)
        .first?
        .appending(path: "squads-mac-avatars")
        ?? FileManager.default.temporaryDirectory.appending(path: "squads-mac-avatars")

    /// Waiting their turn. A conversation shows dozens of faces and each is a
    /// process; enough of those at once and the cooperative pool has nothing
    /// left to finish them with.
    private var backlog = Backlog<String>(limit: atOnce)

    /// The same handful the inline pictures and the chat prefetch each use.
    /// Those queues are separate, so no one of them can starve the others.
    private static let atOnce = 3

    /// This person's slot, made on first ask. Making one starts nothing: the
    /// fetch is queued by `want`, when the face actually appears.
    func slot(of id: String?) -> Slot {
        guard let id else { return nobody }
        if let slot = slots[id] { return slot }
        let slot = Slot()
        slots[id] = slot
        return slot
    }

    /// Queues the fetch, unless the face is already here or on its way.
    func want(_ id: String) {
        guard asked.insert(id).inserted else { return }
        backlog.add(id)
        start()
    }

    /// Starts as many as the limit allows, in the order they were asked for.
    private func start() {
        while let id = backlog.next() {
            Task { [weak self] in await self?.fetch(id) }
        }
    }

    private func fetch(_ id: String) async {
        let found = await Self.bytes(of: id, in: folder)
        slot(of: id).state = found.flatMap(Self.thumbnail).map(State.ready) ?? .missing
        landed += 1
        backlog.finished()
        start()
        // The burst is over, so the redraws it cost are worth a number.
        if backlog.running == 0, backlog.queued == 0 {
            Timing.tally("\(landed) faces landed")
            landed = 0
        }
    }

    /// Faces resolved since the last quiet moment, so a redraw count has a
    /// denominator.
    private var landed = 0

    /// The cached bytes, or nil when nobody set a photo. Off the main actor:
    /// this reads files and runs a process.
    private nonisolated static func bytes(of id: String, in folder: URL) async -> Data? {
        let photo = folder.appending(path: "\(id).img")
        let blank = folder.appending(path: "\(id).none")

        if Cached.fresh(photo, within: keepFor), let data = try? Data(contentsOf: photo),
           !data.isEmpty {
            return data
        }
        if Cached.fresh(blank, within: keepFor) { return nil }

        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        do {
            _ = try await CLI.run(["users", "photo", id, "--output", photo.path])
        } catch let CLI.Failure.exited(code, _) where code == noPhoto {
            // Written down, so no later redraw spends a process on this person.
            FileManager.default.createFile(atPath: blank.path, contents: nil)
            return nil
        } catch {
            // Anything else may be the network. Nothing is written down, so the
            // next run tries again; this run draws the initials.
            return nil
        }
        return try? Data(contentsOf: photo)
    }

    /// What `users photo` exits with when the person simply has no photo.
    private nonisolated static let noPhoto: Int32 = 3

    /// How long a cached answer is trusted. People do change their photo, and
    /// nothing else here would ever notice.
    private nonisolated static let keepFor: TimeInterval = 7 * 24 * 60 * 60

    /// A photo small enough to hold in memory. Graph hands back 1080 by 1080;
    /// sixty of those decoded whole is hundreds of megabytes for a disc 28
    /// points wide.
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

    /// Room for the largest disc drawn, on a Retina screen.
    private nonisolated static let side = 96
}

extension Avatars {
    /// The Graph object id inside a Teams MRI, or the id unchanged when it is
    /// already one. Nil for a bot and for the empty sender some system messages
    /// carry: neither has a photo to ask Graph for.
    nonisolated static func id(of mri: String) -> String? {
        guard !mri.hasPrefix("28:") else { return nil }
        let bare =
            mri.hasPrefix("8:orgid:")
            ? String(mri.dropFirst("8:orgid:".count))
            : mri.hasPrefix("8:lync:") ? String(mri.dropFirst("8:lync:".count)) : mri
        return bare.isEmpty ? nil : bare
    }
}
