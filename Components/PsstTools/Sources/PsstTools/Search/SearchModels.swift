// PSST (L2-D): local message search — models, text normalisation (case + diacritics insensitive, Slovak) and snippets.
import Foundation

public enum IndexedMessageKind: String, Codable, Sendable, CaseIterable {
    case text
    case notice
    case emote
    case image
    case video
    case audio
    case voice
    case file
    case location
    case poll
    case sticker
}

/// The type filter offered in the search screen.
public enum SearchCategory: String, CaseIterable, Identifiable, Sendable {
    case all
    case photos
    case files
    case links

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .all: tr("search_type_all")
        case .photos: tr("search_type_photos")
        case .files: tr("search_type_files")
        case .links: tr("search_type_links")
        }
    }

    var kinds: [IndexedMessageKind]? {
        switch self {
        case .all, .links: nil
        case .photos: [.image, .video, .sticker]
        case .files: [.file, .audio]
        }
    }
}

public struct IndexedMessage: Equatable, Sendable, Identifiable {
    public var eventID: String
    public var roomID: String
    public var roomName: String
    public var senderID: String
    public var senderName: String
    public var timestamp: Date
    public var kind: IndexedMessageKind
    /// The readable text (message body, or caption / file name of media).
    public var body: String

    public var id: String { eventID }

    public init(eventID: String, roomID: String, roomName: String, senderID: String, senderName: String,
                timestamp: Date, kind: IndexedMessageKind, body: String) {
        self.eventID = eventID
        self.roomID = roomID
        self.roomName = roomName
        self.senderID = senderID
        self.senderName = senderName
        self.timestamp = timestamp
        self.kind = kind
        self.body = body
    }

    public var hasLink: Bool { TextNormalizer.containsLink(body) }
}

public struct SearchFilter: Equatable, Sendable {
    public var roomID: String?
    public var senderID: String?
    public var category: SearchCategory

    public init(roomID: String? = nil, senderID: String? = nil, category: SearchCategory = .all) {
        self.roomID = roomID
        self.senderID = senderID
        self.category = category
    }

    public var isEmpty: Bool { roomID == nil && senderID == nil && category == .all }
}

public struct SearchHit: Equatable, Sendable, Identifiable {
    public var message: IndexedMessage
    public var snippet: Snippet

    public var id: String { message.eventID }
}

public struct Snippet: Equatable, Sendable {
    public var text: String
    /// Highlighted ranges as character offsets into `text`.
    public var highlights: [Range<Int>]

    public var attributed: AttributedString {
        var result = AttributedString()
        let characters = Array(text)
        var position = 0
        for range in highlights.sorted(by: { $0.lowerBound < $1.lowerBound }) where range.lowerBound >= position && range.upperBound <= characters.count {
            result += AttributedString(String(characters[position..<range.lowerBound]))
            var bold = AttributedString(String(characters[range]))
            bold.inlinePresentationIntent = .stronglyEmphasized
            result += bold
            position = range.upperBound
        }
        result += AttributedString(String(characters[position...]))
        return result
    }
}

public enum TextNormalizer {
    /// Lower case without diacritics: "Čakám na Ľuboša" → "cakam na lubosa".
    public static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
    }

    /// The search words of a query, folded; punctuation separates words like in the index (unicode61 tokenizer).
    public static func tokens(_ query: String) -> [String] {
        fold(query).split { !($0.isLetter || $0.isNumber) }.map(String.init).filter { !$0.isEmpty }
    }

    /// An FTS5 MATCH expression: every word as a prefix, all required ("cak lub" → "cak"* "lub"*). nil = no words.
    public static func matchExpression(_ query: String) -> String? {
        let words = tokens(query)
        guard !words.isEmpty else { return nil }
        return words.prefix(12).map { "\"\($0.replacingOccurrences(of: "\"", with: "\"\""))\"*" }.joined(separator: " ")
    }

    public static func containsLink(_ text: String) -> Bool {
        text.range(of: #"(?i)\b(https?://|www\.)\S+"#, options: .regularExpression) != nil
    }

    /// A short excerpt around the first matching word with every match highlighted (diacritics-insensitive).
    public static func snippet(_ body: String, query: String, radius: Int = 60) -> Snippet {
        let characters = Array(body.replacingOccurrences(of: "\n", with: " "))
        // Fold character by character so positions in the folded text map back to the original.
        let folded = characters.map { fold(String($0)) }
        var foldedText: [Character] = []
        var originOf: [Int] = []
        for (index, piece) in folded.enumerated() {
            for character in piece {
                foldedText.append(character)
                originOf.append(index)
            }
        }
        var matches: [Range<Int>] = []
        for token in tokens(query) {
            let needle = Array(token)
            guard !needle.isEmpty, needle.count <= foldedText.count else { continue }
            var start = 0
            while start + needle.count <= foldedText.count {
                if Array(foldedText[start..<start + needle.count]) == needle,
                   start == 0 || !(foldedText[start - 1].isLetter || foldedText[start - 1].isNumber) {
                    let lower = originOf[start], upper = originOf[start + needle.count - 1] + 1
                    matches.append(lower..<upper)
                    start += needle.count
                } else {
                    start += 1
                }
            }
        }
        matches = merge(matches)
        let first = matches.first?.lowerBound ?? 0
        let from = max(0, first - radius / 3)
        let to = min(characters.count, max(from + radius, (matches.first?.upperBound ?? 0) + radius))
        var text = String(characters[from..<to])
        var offset = -from
        if from > 0 {
            text = "…" + text
            offset += 1
        }
        if to < characters.count { text += "…" }
        let highlights = matches.compactMap { range -> Range<Int>? in
            guard range.lowerBound >= from, range.upperBound <= to else { return nil }
            return (range.lowerBound + offset)..<(range.upperBound + offset)
        }
        return Snippet(text: text, highlights: highlights)
    }

    private static func merge(_ ranges: [Range<Int>]) -> [Range<Int>] {
        var result: [Range<Int>] = []
        for range in ranges.sorted(by: { $0.lowerBound < $1.lowerBound }) {
            if let last = result.last, range.lowerBound <= last.upperBound {
                result[result.count - 1] = last.lowerBound..<max(last.upperBound, range.upperBound)
            } else {
                result.append(range)
            }
        }
        return result
    }
}
