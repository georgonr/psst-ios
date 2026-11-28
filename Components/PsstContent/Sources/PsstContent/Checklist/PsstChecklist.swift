// PSST (L2c): checklist message — wire format.
//
// A checklist is an ordinary `m.room.message` with msgtype `m.text`, a readable `body` (+ HTML `formatted_body`) and
// one extra top-level content field:
//
//   "eu.macet.psst.checklist": { "id": "…", "title": "…", "items": [{"id": "…", "text": "…"}], "allow_others_to_add": false }
//
// Ticks and additions are reactions (`m.reaction`, annotation) on the checklist event, keyed by readable text:
//   "✅ <item text>"  — tick (toggle = send / redact the own reaction)
//   "➕ <item text>"  — add an item (counted from the author always, from others only when allow_others_to_add)
// The Rust SDK aggregates reactions per key with sender + timestamp on the checklist's timeline item, so who/when comes
// for free, works in E2EE rooms (reactions are encrypted like the message) and every other client shows the ticks as
// readable reaction chips. See PsstChecklistAggregator.
import Foundation

public struct PsstChecklist: Codable, Hashable, Sendable {
    public static let contentKey = "eu.macet.psst.checklist"
    public static let tickPrefix = "✅ "
    public static let addPrefix = "➕ "
    public static let maxItems = 50
    public static let maxItemLength = 100
    public static let maxTitleLength = 120

    public struct Item: Codable, Hashable, Sendable, Identifiable {
        public var id: String
        public var text: String

        public init(id: String, text: String) {
            self.id = id
            self.text = text
        }
    }

    public var id: String
    public var title: String
    public var items: [Item]
    public var allowOthersToAdd: Bool

    enum CodingKeys: String, CodingKey {
        case id, title, items
        case allowOthersToAdd = "allow_others_to_add"
    }

    public init(id: String = PsstChecklist.newID(), title: String, items: [Item], allowOthersToAdd: Bool) {
        self.id = id
        self.title = title
        self.items = items
        self.allowOthersToAdd = allowOthersToAdd
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id)
        title = (try? c.decode(String.self, forKey: .title)) ?? ""
        items = (try? c.decode([Item].self, forKey: .items)) ?? []
        allowOthersToAdd = (try? c.decode(Bool.self, forKey: .allowOthersToAdd)) ?? false
    }

    /// Builds a checklist from user input: trims, drops empty and duplicate (case-insensitive) items, caps lengths.
    public static func make(title: String, itemTexts: [String], allowOthersToAdd: Bool) -> PsstChecklist? {
        var seen = Set<String>()
        var items: [Item] = []
        for raw in itemTexts {
            let text = normalizedItemText(raw)
            guard !text.isEmpty, seen.insert(text.lowercased()).inserted else { continue }
            items.append(Item(id: newID(), text: text))
            if items.count == maxItems { break }
        }
        guard !items.isEmpty else { return nil }
        let title = String(title.trimmingCharacters(in: .whitespacesAndNewlines).prefix(maxTitleLength))
        return PsstChecklist(title: title, items: items, allowOthersToAdd: allowOthersToAdd)
    }

    /// Single line, trimmed, at most `maxItemLength` characters (reaction keys must stay short and unambiguous).
    public static func normalizedItemText(_ raw: String) -> String {
        let oneLine = raw.components(separatedBy: .newlines).joined(separator: " ")
        return String(oneLine.trimmingCharacters(in: .whitespaces).prefix(maxItemLength))
    }

    public static func newID() -> String {
        String(UUID().uuidString.replacingOccurrences(of: "-", with: "").prefix(12)).lowercased()
    }

    // MARK: - Reaction keys

    public static func tickKey(_ text: String) -> String { tickPrefix + text }
    public static func addKey(_ text: String) -> String { addPrefix + text }

    // MARK: - Fallback text for other clients

    /// Plain `body`: "📋 Title" (only when there is a title) followed by one "☐ item" line per item.
    public var body: String {
        var lines: [String] = []
        if !title.isEmpty { lines.append("📋 " + title) }
        lines += items.map { "☐ " + $0.text }
        return lines.joined(separator: "\n")
    }

    /// HTML `formatted_body` (newlines in a plain body collapse in some HTML renderers).
    public var formattedBody: String {
        var html = ""
        if !title.isEmpty { html += "<p><strong>📋 \(Self.escape(title))</strong></p>" }
        html += "<ul>" + items.map { "<li>☐ \(Self.escape($0.text))</li>" }.joined() + "</ul>"
        return html
    }

    /// Cheap pre-check on a timeline body before the event JSON is parsed.
    public static func bodyMayBeChecklist(_ body: String) -> Bool {
        body.contains("☐ ")
    }

    static func escape(_ s: String) -> String {
        s.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
    }

    // MARK: - JSON

    /// `{"eu.macet.psst.checklist": {...}}` — the extra top-level fields merged into the message content when sending.
    public var extraContentJSON: String {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let inner = (try? encoder.encode(self)) ?? Data("{}".utf8)
        return "{\"\(Self.contentKey)\":" + String(decoding: inner, as: UTF8.self) + "}"
    }

    /// The full message content (as sent), for tests and for `send_raw`-style senders.
    public var contentJSONObject: [String: Any] {
        var content: [String: Any] = ["msgtype": "m.text", "body": body, "format": "org.matrix.custom.html", "formatted_body": formattedBody]
        if let data = extraContentJSON.data(using: .utf8),
           let extra = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            content.merge(extra) { _, new in new }
        }
        return content
    }

    /// Reads the checklist from a timeline event's JSON (the whole event with `content`, or just the content).
    public static func decode(eventJSON: String?) -> PsstChecklist? {
        guard let eventJSON, let data = eventJSON.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        let content = (object["content"] as? [String: Any]) ?? object
        return decode(content: content)
    }

    public static func decode(content: [String: Any]) -> PsstChecklist? {
        guard let raw = content[contentKey], JSONSerialization.isValidJSONObject(raw),
              let data = try? JSONSerialization.data(withJSONObject: raw),
              var checklist = try? JSONDecoder().decode(PsstChecklist.self, from: data) else { return nil }
        // Be strict about what we render: normalized, unique, bounded.
        var seen = Set<String>()
        checklist.items = checklist.items.compactMap { item in
            let text = normalizedItemText(item.text)
            guard !text.isEmpty, seen.insert(text.lowercased()).inserted else { return nil }
            return Item(id: item.id, text: text)
        }
        checklist.items = Array(checklist.items.prefix(maxItems))
        checklist.title = String(checklist.title.prefix(maxTitleLength))
        return checklist.items.isEmpty ? nil : checklist
    }
}
