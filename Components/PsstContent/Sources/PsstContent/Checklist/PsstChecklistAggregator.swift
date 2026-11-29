// PSST (L2c): checklist state = checklist content + the reactions aggregated on its timeline item.
import Foundation

/// One aggregated reaction as the timeline delivers it (key + who/when), independent of the app's types.
public struct PsstReaction: Hashable, Sendable {
    public struct Sender: Hashable, Sendable {
        public let userID: String
        public let date: Date
        public init(userID: String, date: Date) {
            self.userID = userID
            self.date = date
        }
    }

    public let key: String
    public let senders: [Sender]

    public init(key: String, senders: [Sender]) {
        self.key = key
        self.senders = senders
    }
}

public struct PsstChecklistState: Hashable, Sendable {
    public struct Tick: Hashable, Sendable {
        public let userID: String
        public let date: Date
    }

    public struct ItemState: Hashable, Sendable, Identifiable {
        public let id: String
        public let text: String
        /// Set for items added after creation (via a "➕ text" reaction).
        public let addedBy: String?
        public let addedAt: Date?
        /// Oldest first.
        public let ticks: [Tick]

        public var isDone: Bool { !ticks.isEmpty }
        public var tickKey: String { PsstChecklist.tickKey(text) }
        public var addKey: String { PsstChecklist.addKey(text) }

        public func isTicked(by userID: String) -> Bool { ticks.contains { $0.userID == userID } }
    }

    public let checklist: PsstChecklist
    public let authorID: String
    public let items: [ItemState]
    /// Reaction keys represented in the checklist itself; the app hides them from the normal reaction strip.
    public let consumedReactionKeys: Set<String>

    public var doneCount: Int { items.filter(\.isDone).count }

    public func canAdd(userID: String) -> Bool {
        userID == authorID || checklist.allowOthersToAdd
    }

    /// Whether `text` would be a new, valid item.
    public func canAddItem(text: String) -> Bool {
        let normalized = PsstChecklist.normalizedItemText(text)
        return !normalized.isEmpty && items.count < PsstChecklist.maxItems
            && !items.contains { $0.text.lowercased() == normalized.lowercased() }
    }

    /// The reaction key the given user toggles to add `text`, nil when not allowed / invalid.
    public func addReactionKey(text: String, userID: String) -> String? {
        guard canAdd(userID: userID), canAddItem(text: text) else { return nil }
        return PsstChecklist.addKey(PsstChecklist.normalizedItemText(text))
    }
}

public enum PsstChecklistAggregator {
    public static func aggregate(checklist: PsstChecklist, authorID: String, reactions: [PsstReaction]) -> PsstChecklistState {
        var consumed = Set<String>()
        var texts = Set(checklist.items.map { $0.text.lowercased() })

        // 1. additions, ordered by the earliest valid adder
        struct Addition { let text: String; let sender: PsstReaction.Sender; let key: String }
        var additions: [Addition] = []
        for reaction in reactions where reaction.key.hasPrefix(PsstChecklist.addPrefix) {
            let text = PsstChecklist.normalizedItemText(String(reaction.key.dropFirst(PsstChecklist.addPrefix.count)))
            let valid = reaction.senders
                .filter { $0.userID == authorID || checklist.allowOthersToAdd }
                .sorted { $0.date < $1.date }
            guard !text.isEmpty, let first = valid.first else { continue }
            consumed.insert(reaction.key)
            additions.append(Addition(text: text, sender: first, key: reaction.key))
        }
        additions.sort { ($0.sender.date, $0.text) < ($1.sender.date, $1.text) }

        var itemStates: [(id: String, text: String, addedBy: String?, addedAt: Date?)] =
            checklist.items.map { ($0.id, $0.text, nil, nil) }
        for addition in additions where itemStates.count < PsstChecklist.maxItems {
            guard texts.insert(addition.text.lowercased()).inserted else { continue } // already an item: just consumed
            itemStates.append(("add:" + addition.text, addition.text, addition.sender.userID, addition.sender.date))
        }

        // 2. ticks: "✅ text" matching an item (case-insensitive)
        var ticksByText: [String: [PsstChecklistState.Tick]] = [:]
        let known = Set(itemStates.map { $0.text.lowercased() })
        for reaction in reactions where reaction.key.hasPrefix(PsstChecklist.tickPrefix) {
            let text = PsstChecklist.normalizedItemText(String(reaction.key.dropFirst(PsstChecklist.tickPrefix.count))).lowercased()
            guard known.contains(text), !reaction.senders.isEmpty else { continue }
            consumed.insert(reaction.key)
            ticksByText[text, default: []] += reaction.senders.map { .init(userID: $0.userID, date: $0.date) }
        }

        let items = itemStates.map { item in
            PsstChecklistState.ItemState(id: item.id, text: item.text, addedBy: item.addedBy, addedAt: item.addedAt,
                                         ticks: (ticksByText[item.text.lowercased()] ?? []).sorted { $0.date < $1.date })
        }
        return PsstChecklistState(checklist: checklist, authorID: authorID, items: items, consumedReactionKeys: consumed)
    }
}
