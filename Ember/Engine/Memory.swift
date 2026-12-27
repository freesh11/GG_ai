import Foundation

/// Lasting facts the background pass keeps about a chat.
struct MemoryFacts: Codable, Equatable {
    var user: [String] = []
    var relationship: [String] = []
    var plot: [String] = []

    var isEmpty: Bool { user.isEmpty && relationship.isEmpty && plot.isEmpty }

    /// Injected right before the latest user message ("depth 2").
    var text: String {
        var lines: [String] = []
        if !user.isEmpty { lines.append("About {{user}}: " + user.joined(separator: "; ")) }
        if !relationship.isEmpty { lines.append("{{char}} and {{user}}: " + relationship.joined(separator: "; ")) }
        if !plot.isEmpty { lines.append("Story threads to keep: " + plot.joined(separator: "; ")) }
        return lines.isEmpty ? "" : "Background (stay consistent with it, but only bring it up when it fits what's happening now):\n" + lines.joined(separator: "\n")
    }
}

/// Long-term memory for one chat: a rolling story summary, sticky facts, and a meaning vector per message.
struct ChatMemory: Codable {
    var summary = ""
    var facts = MemoryFacts()
    /// How many messages (from the start) the summary and facts already cover.
    var summarizedCount = 0
    /// First message of the chat this memory belongs to; a new chat starts a fresh memory.
    var firstMessageID: UUID?
    /// Key moments saved for good: they outlast "New chat". Optional so older memory still loads.
    var moments: [Moment]?
    /// Side characters met so far, "Name (who): feelings; heard…", kept after they leave.
    var people: [String]?
    /// Message ID → vector of the text it had when embedded.
    var vectors: [String: StoredVector] = [:]
    /// Where everyone is right now (place, positions, what they're on, contact, clothing), as of `sceneAfter`.
    /// Optional so memory saved by older versions still loads.
    var scene: String?
    var sceneAfter: UUID?
    /// {{char}}'s current mood and where they stand with {{user}}, in words (tracked with the scene).
    var mood: String?
    var bond: String?
    /// Side characters present right now, each with how they feel and what they want (tracked with the scene).
    var others: String?

    struct Moment: Codable, Identifiable, Hashable {
        var id = UUID()
        var text: String
        var pinned = false
    }

    /// What a new chat starts with: only the saved moments.
    func carriedOver() -> ChatMemory { ChatMemory(moments: moments) }

    /// Facts plus the saved moments (all pinned ones and the newest few others), for the prompt.
    var promptFacts: String {
        let all = moments ?? []
        let recent = Set(all.filter { !$0.pinned }.suffix(8).map(\.id))
        let lines = all.filter { $0.pinned || recent.contains($0.id) }.map { "- " + $0.text }
        return [facts.text, lines.isEmpty ? "" : "Key moments (already happened; remember them, bring one up only when it fits):\n" + lines.joined(separator: "\n")]
            .filter { !$0.isEmpty }.joined(separator: "\n")
    }

    /// Adds new key moments, skipping repeats. Keeps every pinned one and the newest 30 others.
    mutating func addMoments(_ new: [String]) {
        var all = moments ?? []
        func key(_ s: String) -> String { s.lowercased().filter { $0.isLetter || $0.isNumber } }
        var seen = Set(all.map { key($0.text) })
        for t in new {
            let text = t.trimmingCharacters(in: .whitespacesAndNewlines)
            if !key(text).isEmpty && seen.insert(key(text)).inserted { all.append(Moment(text: String(text.prefix(300)))) }
        }
        var extra = all.filter { !$0.pinned }.count - 30
        all.removeAll { m in
            guard extra > 0, !m.pinned else { return false }
            extra -= 1
            return true
        }
        moments = all
    }

    struct StoredVector: Codable {
        var hash: UInt64
        var data: Data
        var floats: [Float] { data.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } }
        init(hash: UInt64, floats: [Float]) {
            self.hash = hash
            self.data = floats.withUnsafeBufferPointer { Data(buffer: $0) }
        }
    }

    func vector(for m: ChatMessage) -> [Float]? {
        guard let v = vectors[m.id.uuidString], v.hash == Memory.hash(m.text) else { return nil }
        return v.floats
    }
}

/// The parts of memory that are plain logic (tested on their own).
enum Memory {
    /// Stable across launches (Swift's hashValue isn't), so stored vectors can tell when a message was edited.
    static func hash(_ text: String) -> UInt64 {
        var h: UInt64 = 0xcbf2_9ce4_8422_2325
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x0000_0100_0000_01b3 }
        return h
    }

    static func normalized(_ v: [Float]) -> [Float] {
        let n = sqrt(v.reduce(0) { $0 + $1 * $1 })
        return n > 0 ? v.map { $0 / n } : v
    }

    static func dot(_ a: [Float], _ b: [Float]) -> Float {
        var s: Float = 0
        for i in 0..<min(a.count, b.count) { s += a[i] * b[i] }
        return s
    }

    /// The `k` older messages closest in meaning to the query, oldest first. Brute force: a few thousand
    /// 384-number vectors take well under a millisecond, the same work sqlite-vec would do.
    /// Only messages that really match (bge-small scores unrelated chat lines ~0.4–0.55), so nothing random comes back.
    static func recall(query: [Float], from older: [ChatMessage], memory: ChatMemory, k: Int = 4,
                       minScore: Float = 0.62) -> [ChatMessage] {
        let scored = older.compactMap { m -> (ChatMessage, Float)? in
            guard let v = memory.vector(for: m), !m.text.isEmpty else { return nil }
            let score = dot(query, v)
            return score >= minScore ? (m, score) : nil
        }
        let top = scored.sorted { $0.1 > $1.1 }.prefix(k).map { $0.0.id }
        return older.filter { top.contains($0.id) }
    }

    /// Takes the model's updated lists, drops repeats (ignoring case and punctuation) and keeps them short.
    static func dedupe(_ items: [String], cap: Int = 10) -> [String] {
        var seen = Set<String>(), out: [String] = []
        for raw in items {
            let item = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            let key = item.lowercased().filter { $0.isLetter || $0.isNumber }
            guard !key.isEmpty, !seen.contains(key) else { continue }
            seen.insert(key)
            out.append(item)
        }
        return Array(out.suffix(cap)) // the newest matter most
    }

    /// Reads the background pass's answer: {"summary": "...", "user": [...], "relationship": [...], "plot": [...]}.
    /// Tolerates text around the JSON. Returns nil if there's no usable summary.
    static func parseUpdate(_ text: String) -> (summary: String, facts: MemoryFacts)? {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close,
              let obj = try? JSONSerialization.jsonObject(with: Data(text[open...close].utf8)) as? [String: Any],
              let summary = (obj["summary"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !summary.isEmpty
        else { return nil }
        func list(_ k: String) -> [String] {
            if let a = obj[k] as? [Any] { return dedupe(a.compactMap { $0 as? String }) }
            if let s = obj[k] as? String, !s.isEmpty { return [s] }
            return []
        }
        let facts = MemoryFacts(user: list("user"), relationship: list("relationship"), plot: list("plot"))
        return (String(summary.prefix(2000)), facts)
    }

    /// The tracker's {"scene", "mood", "relationship"} answer (mood/relationship optional).
    /// `others` is "" when the tracker says nobody else is there, nil when it didn't say.
    static func parseTracker(_ text: String) -> (scene: String, mood: String?, bond: String?, others: String?)? {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close,
              let obj = try? JSONSerialization.jsonObject(with: Data(text[open...close].utf8)) as? [String: Any]
        else { return nil }
        func field(_ k: String) -> String? {
            guard let v = (obj[k] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !v.isEmpty else { return nil }
            return String(v.prefix(k == "others" ? 600 : 500))
        }
        guard let scene = field("scene") else { return nil }
        var others = field("others")
        if let o = others, o.lowercased().trimmingCharacters(in: .punctuationCharacters).hasPrefix("none") { others = "" }
        return (scene, field("mood"), field("relationship"), others)
    }

    static func personName(_ entry: String) -> String {
        String(entry.prefix { $0 != "(" && $0 != ":" }).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
    }

    /// Newer entries replace the same person's older one; the 8 most recently seen are kept.
    /// `skip`: {{char}} and {{user}}, who aren't side characters.
    static func mergePeople(_ old: [String], _ new: [String], skip: [String] = []) -> [String] {
        var out = old
        for raw in new {
            let entry = String(raw.trimmingCharacters(in: .whitespacesAndNewlines).prefix(300))
            let name = personName(entry)
            guard entry.contains(":"), !name.isEmpty, name.count <= 30, !skip.contains(where: { $0.lowercased() == name }) else { continue }
            out.removeAll { personName($0) == name }
            out.append(entry)
        }
        return Array(out.suffix(8))
    }

    /// The new key moments and side characters in the background pass's answer.
    static func parseExtras(_ text: String) -> (moments: [String], people: [String]) {
        guard let open = text.firstIndex(of: "{"), let close = text.lastIndex(of: "}"), open < close,
              let obj = try? JSONSerialization.jsonObject(with: Data(text[open...close].utf8)) as? [String: Any]
        else { return ([], []) }
        func list(_ k: String) -> [String] { (obj[k] as? [Any])?.compactMap { $0 as? String } ?? [] }
        return (Array(list("moments").prefix(2)), list("people"))
    }

    /// Most tokens the whole prompt may use: about 6,000 of recent chat on top of the fixed parts
    /// (instructions, summary, memories, facts), never over 12,000, and within the context size.
    static func promptLimit(contextSize: Int, maxTokens: Int, fixedTokens: Int) -> Int {
        let total = max(256, min(12_000, contextSize - maxTokens - 64))
        return min(total, fixedTokens + 6_000)
    }
}
