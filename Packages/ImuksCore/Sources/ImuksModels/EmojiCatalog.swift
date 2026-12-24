/// Emoji to react with. iOS has no picker of its own to offer outside the keyboard.
public nonisolated struct EmojiCatalog: Sendable {
    public struct Emoji: Sendable, Hashable, Identifiable {
        public let id: String
        /// Unicode's, in lower case.
        public let name: String
    }

    public struct Group: Sendable, Identifiable {
        public enum Kind: Sendable { case people, nature, food, activities, objects }

        public let kind: Kind
        public let emoji: [Emoji]
        public var id: Kind { kind }
    }

    /// The ones offered right away.
    public static let quick = ["👍", "❤️", "😂", "😮", "😢", "🙏"]
    public static let shared = EmojiCatalog()

    public let groups: [Group]

    private init() {
        func emoji(_ ranges: [ClosedRange<UInt32>]) -> [Emoji] {
            ranges.joined().compactMap(Unicode.Scalar.init).compactMap { scalar in
                let properties = scalar.properties
                guard properties.isEmojiPresentation, !properties.isEmojiModifier,
                    !(0x1F1E6...0x1F1FF).contains(scalar.value) // letters that make flags
                else { return nil }
                return Emoji(id: String(scalar), name: (properties.name ?? "").lowercased())
            }
        }
        let heart = Emoji(id: "❤️", name: "red heart")
        groups = [
            Group(
                kind: .people,
                emoji: emoji([0x1F600...0x1F64F, 0x1F910...0x1F917, 0x1F920...0x1F92F, 0x1F970...0x1F97A, 0x1F9D0...0x1F9D0])
                    + [heart]
                    + emoji([
                        0x1F493...0x1F49F, 0x1F5A4...0x1F5A4, 0x1F90D...0x1F90F, 0x1F9E1...0x1F9E1, 0x1F440...0x1F450,
                        0x1F918...0x1F91F, 0x1F4AA...0x1F4AF, 0x1F466...0x1F483, 0x1F930...0x1F93E, 0x1F9D1...0x1F9DF,
                        0x1FAE0...0x1FAE8, 0x1FAF0...0x1FAF8,
                    ])
            ),
            Group(kind: .nature, emoji: emoji([0x1F400...0x1F43F, 0x1F980...0x1F9AE, 0x1F300...0x1F344, 0x2600...0x2615, 0x26A1...0x26AB, 0x26C4...0x26C5])),
            Group(kind: .food, emoji: emoji([0x1F345...0x1F37F, 0x1F950...0x1F96F, 0x1F9C0...0x1F9CB])),
            Group(kind: .activities, emoji: emoji([0x1F380...0x1F3FA, 0x26BD...0x26BE, 0x1F680...0x1F6FC, 0x1F93F...0x1F945])),
            Group(
                kind: .objects,
                emoji: emoji([
                    0x1F451...0x1F465, 0x1F484...0x1F492, 0x1F4A0...0x1F4A9, 0x1F4B0...0x1F53D, 0x1F550...0x1F567,
                    0x2705...0x2757, 0x2795...0x2797, 0x2B1B...0x2B55, 0x231A...0x23F3,
                ])
            ),
        ]
    }

    /// Those whose name has every word of the query in it.
    public func search(_ query: String) -> [Emoji] {
        let words = query.lowercased().split(separator: " ")
        return groups.flatMap(\.emoji).filter { emoji in words.allSatisfy { emoji.name.contains($0) } }
    }
}
