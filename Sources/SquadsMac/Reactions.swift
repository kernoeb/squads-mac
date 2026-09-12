import Foundation

/// One reaction on a message: the key Teams stores it under, and everyone who
/// used it.
struct Reaction: Identifiable, Equatable, Sendable {
    /// Raw, as Teams stores it: `like` for a built-in, `<name>;<object id>` for
    /// a custom emote.
    let key: String
    /// The MRIs behind it, in the order Teams lists them.
    var who: [String]
    /// Whether you are one of them, which is what a click takes back.
    var mine: Bool

    var id: String { key }
    var count: Int { who.count }

    /// The object id to fetch an image for, or nil for a built-in emoji.
    var emote: String? { Emote.objectID(of: key) }
}

/// Custom emotes, which a tenant uploads and Teams serves as images.
enum Emote {
    /// The object id inside a custom emote's key, or nil for a built-in.
    ///
    /// The semicolon is the whole of the difference. A tenant may name one
    /// `heart`, so the name proves nothing and must never be checked first.
    static func objectID(of key: String) -> String? {
        guard let semicolon = key.firstIndex(of: ";") else { return nil }
        let name = key[..<semicolon]
        let object = key[key.index(after: semicolon)...]
        guard !name.isEmpty, !object.isEmpty else { return nil }
        return String(object)
    }

    /// The tenant's own name for a custom emote, or nil for a built-in.
    static func name(of key: String) -> String? {
        guard let semicolon = key.firstIndex(of: ";") else { return nil }
        let name = key[..<semicolon]
        guard !name.isEmpty, key.index(after: semicolon) < key.endIndex else { return nil }
        return String(name)
    }
}

/// One row of `squads-cli chats reactions`, which is how a reaction arriving on
/// the stream is read back.
struct ReactionRow: Decodable, Sendable {
    let reaction: String
    let userMri: String

    private enum Key: String, CodingKey {
        case reaction
        case userMri = "user_mri"
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: Key.self)
        reaction = try c.decode(String.self, forKey: .reaction)
        userMri = try c.decodeIfPresent(String.self, forKey: .userMri) ?? ""
    }

    init(reaction: String, userMri: String) {
        self.reaction = reaction
        self.userMri = userMri
    }
}

extension Reaction {
    /// The reactions of a fetched message, in the order Teams grouped them.
    static func from(_ emotions: [FetchedMessage.Emotion]?, me: String?) -> [Reaction] {
        (emotions ?? []).compactMap { emotion in
            let who = (emotion.users ?? []).map(\.mri)
            guard !who.isEmpty else { return nil }
            return Reaction(key: emotion.key, who: who, mine: me.map(who.contains) ?? false)
        }
    }

    /// The same thing out of the flat rows `chats reactions` prints. One row per
    /// person, so they are grouped back onto their key, first seen first.
    static func from(_ rows: [ReactionRow], me: String?) -> [Reaction] {
        var order: [String] = []
        var who: [String: [String]] = [:]
        for row in rows where !row.reaction.isEmpty {
            if who[row.reaction] == nil { order.append(row.reaction) }
            who[row.reaction, default: []].append(row.userMri)
        }
        return order.map { key in
            let people = who[key] ?? []
            return Reaction(key: key, who: people, mine: me.map(people.contains) ?? false)
        }
    }
}

/// The built-in Teams emoji, so a reaction key can be drawn as a character.
///
/// Loaded once from `squads-cli emoji list` and kept on disk: it is sixteen
/// hundred entries that change a few times a year. Deliberately not an
/// `ObservableObject` — every reaction on screen would watch it, and it lands
/// once a launch.
@MainActor
final class Emoji {
    static let shared = Emoji()

    private var characters: [String: String] = [:]
    /// Metadata order, which is the order Teams' own picker uses.
    private(set) var ordered: [Entry] = []

    struct Entry: Codable, Sendable, Identifiable {
        let key: String
        let character: String
        let name: String

        var id: String { key }
    }

    /// What a key draws as, or nil when this build has never heard of it. A
    /// custom emote is not here: it has an image, not a character.
    func character(of key: String) -> String? {
        Self.character(of: key, in: characters)
    }

    nonisolated static func character(of key: String, in characters: [String: String]) -> String? {
        if let known = characters[key] { return known }
        // Teams sends a toned reaction as `<key>-tone1`, and lists only the
        // untoned emoji.
        guard let dash = key.range(of: "-tone", options: .backwards) else { return nil }
        guard let tone = Int(key[dash.upperBound...]), (1...5).contains(tone) else { return nil }
        guard let base = characters[String(key[..<dash.lowerBound])] else { return nil }
        return base + tones[tone - 1]
    }

    /// Skin tone modifiers, in the order Teams numbers them.
    private nonisolated static let tones = ["\u{1F3FB}", "\u{1F3FC}", "\u{1F3FD}", "\u{1F3FE}", "\u{1F3FF}"]

    /// The quick reactions offered first, which are Teams' own six.
    static let quick = ["like", "heart", "laugh", "surprised", "sad", "angry"]

    private var loaded = false

    /// Reads the catalogue, from disk when it is fresh and from the CLI
    /// otherwise. Called once at startup, beside the other opening fetches.
    func load() async {
        guard !loaded else { return }
        loaded = true
        guard let entries = await Self.catalogue(at: Self.file) else { return }
        ordered = entries
        characters = Dictionary(entries.map { ($0.key, $0.character) }) { first, _ in first }
    }

    private nonisolated static let file = FileManager.default
        .urls(for: .cachesDirectory, in: .userDomainMask)
        .first?
        .appending(path: "squads-mac-emoji.json")
        ?? FileManager.default.temporaryDirectory.appending(path: "squads-mac-emoji.json")

    /// Off the main actor: this reads a file and may run a process.
    private nonisolated static func catalogue(at file: URL) async -> [Entry]? {
        if Cached.fresh(file, within: keepFor), let data = try? Data(contentsOf: file),
           let entries = try? JSONDecoder().decode([Entry].self, from: data), !entries.isEmpty {
            return entries
        }
        guard let entries = try? await CLI.json([Entry].self, ["emoji", "list"]), !entries.isEmpty
        else {
            // A stale file still draws every emoji correctly, and is a better
            // answer than raw keys until the next launch manages the fetch.
            guard let data = try? Data(contentsOf: file) else { return nil }
            return try? JSONDecoder().decode([Entry].self, from: data)
        }
        try? JSONEncoder().encode(entries).write(to: file)
        return entries
    }

    /// Teams adds emoji a few times a year, so a month-old list is current.
    private nonisolated static let keepFor: TimeInterval = 30 * 24 * 60 * 60
}

/// Whether something written down is recent enough to trust. The avatars, the
/// emotes and the emoji catalogue all ask the same question.
enum Cached {
    static func fresh(_ file: URL, within: TimeInterval) -> Bool {
        guard
            let changed = try? file.resourceValues(forKeys: [.contentModificationDateKey])
                .contentModificationDate
        else { return false }
        return Date().timeIntervalSince(changed) < within
    }
}
