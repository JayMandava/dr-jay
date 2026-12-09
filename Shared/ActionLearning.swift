import Foundation

struct ActionFeedback: Codable, Equatable, Sendable {
    enum Surface: String, Codable, CaseIterable, Sendable {
        case foodIdeas, checklist

        var title: String { self == .foodIdeas ? "Food Ideas" : "Improvement Checklist" }
    }

    enum Rating: String, Codable, Sendable { case liked, disliked }

    struct Item: Codable, Equatable, Identifiable, Sendable {
        let surface: Surface
        let window: String
        let action: String
        let goal: String?
        var strategy: String? = nil

        var id: String { "\(surface.rawValue)/\(window)/\(goal ?? "")/\(FoodMemoryStore.normalized(action))" }

        var category: String {
            if let strategy { return strategy }
            let words = Set(FoodMemoryStore.normalized(action).split(separator: " ").map(String.init))
            let groups: [(String, Set<String>)] = [
                ("food swaps", ["swap", "replace", "instead", "substitute"]),
                ("planning ahead", ["plan", "prepare", "prep", "reminder", "decide", "schedule", "pack"]),
                ("logging and checking", ["log", "record", "check", "tracked"]),
                ("walking breaks", ["walk", "walking", "errand", "route"]),
                ("snacks", ["snack", "fruit", "yogurt", "curd"]),
                ("vegetable add-ins", ["vegetable", "vegetables", "greens", "spinach", "salad"]),
                ("legume meals", ["lentil", "lentils", "dal", "bean", "beans", "chickpea", "chickpeas", "tofu"])
            ]
            return groups.first { !words.isDisjoint(with: $0.1) }?.0
                ?? goal.map { "\($0) actions" } ?? "meal ideas"
        }
    }

    struct Event: Codable, Equatable, Identifiable, Sendable {
        enum Kind: String, Codable, Sendable {
            case shown, liked, disliked, ratingCleared, completed, unchecked
        }

        let id: UUID
        let timestamp: TimeInterval
        let kind: Kind

        init(_ kind: Kind, now: Date) {
            id = UUID()
            timestamp = now.timeIntervalSince1970
            self.kind = kind
        }
    }

    let item: Item
    private(set) var events: [Event] = []

    var rating: Rating? {
        for event in events.reversed() {
            switch event.kind {
            case .liked: return .liked
            case .disliked: return .disliked
            case .ratingCleared: return nil
            default: continue
            }
        }
        return nil
    }

    var completion: Bool? {
        events.last { $0.kind == .completed || $0.kind == .unchecked }.map { $0.kind == .completed }
    }

    mutating func record(_ kind: Event.Kind, now: Date) {
        if events.isEmpty { events.append(Event(.shown, now: now)) }
        switch kind {
        case .shown: return
        case .liked where rating == .liked, .disliked where rating == .disliked,
             .ratingCleared where rating == nil, .completed where completion == true,
             .unchecked where completion == false: return
        default: break
        }
        let timestamp = max(now.timeIntervalSince1970, (events.last?.timestamp ?? 0).nextUp)
        events.append(Event(kind, now: Date(timeIntervalSince1970: timestamp)))
    }

    static func merged(_ existing: [Self], with imported: [Self]) -> [Self] {
        var byID: [String: Self] = [:]
        for record in existing + imported {
            guard !record.events.isEmpty, !FoodMemoryStore.normalized(record.item.action).isEmpty else { continue }
            var combined = byID[record.item.id] ?? Self(item: record.item)
            var seen = Set(combined.events.map(\.id))
            combined.events += record.events.filter { seen.insert($0.id).inserted }
            combined.events.sort {
                ($0.timestamp, $0.kind == .shown ? 0 : 1, $0.id.uuidString) < ($1.timestamp, $1.kind == .shown ? 0 : 1, $1.id.uuidString)
            }
            // If two devices opened the same suggestion, keep its earliest impression.
            var sawImpression = false
            combined.events.removeAll {
                guard $0.kind == .shown else { return false }
                defer { sawImpression = true }
                return sawImpression
            }
            byID[record.item.id] = combined
        }
        return byID.values.sorted { $0.item.id < $1.item.id }
    }
}

struct ActionLearningProfile: Sendable {
    struct Pattern: Sendable {
        let category: String
        let shown: Int
        let completed: Int
        let liked: Int
        let disliked: Int

        var score: Int {
            if disliked > liked { return -3 * (disliked - liked) }
            return 2 * (liked - disliked) + completed
        }
        var detail: String {
            "\(category): \(completed) of \(shown) shown items checked off, \(liked) liked, \(disliked) disliked"
        }
    }

    let records: [ActionFeedback]

    func patterns(for surface: ActionFeedback.Surface) -> [Pattern] {
        let grouped = Dictionary(grouping: records.filter { $0.item.surface == surface }, by: \.item.category)
        return grouped.map { category, entries in
            Pattern(category: category, shown: entries.count,
                    completed: entries.filter { $0.completion == true }.count,
                    liked: entries.filter { $0.rating == .liked }.count,
                    disliked: entries.filter { $0.rating == .disliked }.count)
        }.sorted { ($0.shown, $0.category) > ($1.shown, $1.category) }
    }

    func guidance(for surface: ActionFeedback.Surface) -> String? {
        let evidence = patterns(for: surface).filter { $0.completed + $0.liked + $0.disliked > 0 }
        guard !evidence.isEmpty else { return nil }
        let ranked = evidence.sorted { ($0.score, $0.category) > ($1.score, $1.category) }
        let positive = ranked.filter { $0.score > 0 }.prefix(2)
        let negative = ranked.reversed().filter { $0.disliked > $0.liked }.prefix(2)
        let lines = positive.map { "Favor \($0.category) when relevant. Evidence: \($0.detail)." }
            + negative.map { "Offer fewer \($0.category). Evidence: \($0.detail)." }
        guard !lines.isEmpty else { return nil }
        return "Past feedback, when it fits today. Unchecked or unrated items are unknown. " + lines.joined(separator: " ")
    }

    func rank<Value>(_ candidates: [Value], for surface: ActionFeedback.Surface,
                     action: (Value) -> ActionFeedback.Item) -> [Value] {
        let scores = Dictionary(uniqueKeysWithValues: patterns(for: surface).map { ($0.category, $0.score) })
        let ranked: [(index: Int, candidate: Value, score: Int)] = candidates.enumerated().map { index, candidate in
            (index, candidate, scores[action(candidate).category, default: 0])
        }
        let sorted = ranked.sorted { lhs, rhs in
            if lhs.score == rhs.score { return lhs.index < rhs.index }
            return lhs.score > rhs.score
        }
        return sorted.map(\.candidate)
    }

    var evidence: [String] {
        ActionFeedback.Surface.allCases.flatMap { surface in
            patterns(for: surface).filter { $0.shown >= 2 && $0.completed + $0.liked + $0.disliked > 0 }
                .prefix(2).map { "\(surface.title) — \($0.detail)." }
        }
    }
}
