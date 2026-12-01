import Foundation

/// Reads SillyTavern / Chub / TavernAI character cards (PNG with embedded data, or JSON; spec v1, v2 and v3).
enum CardImporter {
    enum ImportError: LocalizedError {
        case noCardData, badJSON, unreadable, plainImage(String)
        var errorDescription: String? {
            switch self {
            case .plainImage(let kind): return "This is a plain \(kind) image, not a character card. On Chub, use the character's Download button and choose PNG (or JSON), then save it to Files."
            case .noCardData: return "This PNG has no character data in it. Download the card as PNG from Chub (not a screenshot), or use the JSON file."
            case .badJSON: return "This file isn't a character card the app understands."
            case .unreadable: return "Couldn't read the file."
            }
        }
    }

    struct Result {
        var card: CharacterCard
        var avatarPNG: Data?
    }

    static func importFile(at url: URL) throws -> Result {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        if let data = try? Data(contentsOf: url) { return try importData(data) }
        // Files in iCloud Drive or other providers may need a coordinated read (this downloads them first).
        var coordError: NSError?
        var read: Data?
        NSFileCoordinator().coordinate(readingItemAt: url, options: .withoutChanges, error: &coordError) { u in
            read = try? Data(contentsOf: u)
        }
        guard let data = read else { throw ImportError.unreadable }
        return try importData(data)
    }

    static func importData(_ data: Data) throws -> Result {
        if isPNG(data) {
            let texts = pngTextChunks(data)
            // Prefer the v3 chunk, fall back to the classic "chara" chunk.
            for key in ["ccv3", "chara"] {
                if let b64 = texts[key],
                   let decoded = Data(base64Encoded: b64.trimmingCharacters(in: .whitespacesAndNewlines),
                                      options: .ignoreUnknownCharacters),
                   let card = try? parseJSON(decoded) {
                    return Result(card: card, avatarPNG: data)
                }
            }
            throw ImportError.noCardData
        }
        if data.starts(with: [0xFF, 0xD8]) { throw ImportError.plainImage("JPEG") }
        if data.count > 12, data[8..<12] == Data("WEBP".utf8) { throw ImportError.plainImage("WEBP") }
        if data.count > 12, data[4..<8] == Data("ftyp".utf8) { throw ImportError.plainImage("HEIC") }
        return Result(card: try parseJSON(data), avatarPNG: nil)
    }

    static func isPNG(_ data: Data) -> Bool {
        data.count > 8 && data.prefix(8) == Data([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
    }

    /// Returns keyword → text for tEXt and uncompressed iTXt chunks.
    static func pngTextChunks(_ data: Data) -> [String: String] {
        var result: [String: String] = [:]
        let bytes = [UInt8](data)
        var i = 8
        while i + 8 <= bytes.count {
            let len = Int(bytes[i]) << 24 | Int(bytes[i + 1]) << 16 | Int(bytes[i + 2]) << 8 | Int(bytes[i + 3])
            let type = String(bytes: bytes[(i + 4)..<(i + 8)], encoding: .ascii) ?? ""
            let start = i + 8
            let end = start + len
            guard len >= 0, end <= bytes.count else { break }
            let body = Array(bytes[start..<end])
            if type == "tEXt", let nul = body.firstIndex(of: 0) {
                let key = String(bytes: body[0..<nul], encoding: .isoLatin1) ?? ""
                let text = String(bytes: body[(nul + 1)...], encoding: .isoLatin1) ?? ""
                result[key.lowercased()] = text
            } else if type == "iTXt", let nul = body.firstIndex(of: 0), nul + 2 < body.count {
                let key = String(bytes: body[0..<nul], encoding: .isoLatin1) ?? ""
                let compressed = body[nul + 1] != 0
                var p = nul + 3
                // skip language tag and translated keyword
                for _ in 0..<2 {
                    if let z = body[p...].firstIndex(of: 0) { p = z + 1 } else { p = body.count }
                }
                if !compressed, p <= body.count {
                    result[key.lowercased()] = String(decoding: body[p...], as: UTF8.self)
                }
            } else if type == "IEND" {
                break
            }
            i = end + 4 // skip CRC
        }
        return result
    }

    static func parseJSON(_ data: Data) throws -> CharacterCard {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ImportError.badJSON }
        let d = (obj["data"] as? [String: Any]) ?? obj

        func str(_ keys: String...) -> String {
            for k in keys { if let v = d[k] as? String, !v.isEmpty { return v } }
            for k in keys { if let v = obj[k] as? String, !v.isEmpty { return v } }
            return ""
        }

        let name = str("name", "char_name")
        guard !name.isEmpty || !str("description", "char_persona").isEmpty else { throw ImportError.badJSON }

        var card = CharacterCard(name: name.isEmpty ? "Imported Character" : name)
        card.description = str("description", "char_persona")
        card.personality = str("personality")
        card.scenario = str("scenario", "world_scenario")
        card.firstMessage = str("first_mes", "char_greeting")
        card.exampleMessages = str("mes_example", "example_dialogue")
        card.systemPrompt = str("system_prompt")
        card.postHistoryInstructions = str("post_history_instructions")
        card.creatorNotes = str("creator_notes", "creatorcomment")
        card.alternateGreetings = (d["alternate_greetings"] as? [String]) ?? []
        card.tags = (d["tags"] as? [String]) ?? []

        if let book = d["character_book"] as? [String: Any], let entries = book["entries"] as? [[String: Any]] {
            card.lorebook = entries.compactMap { e in
                let content = e["content"] as? String ?? ""
                guard !content.isEmpty else { return nil }
                let keys = (e["keys"] as? [String]) ?? (e["key"] as? [String]) ?? []
                return LoreEntry(keys: keys, content: content,
                                 enabled: e["enabled"] as? Bool ?? true,
                                 constant: e["constant"] as? Bool ?? false)
            }
        }
        return card
    }

    /// Writes the character as a SillyTavern v2 JSON card (works in Chub, SillyTavern and this app).
    static func exportJSON(_ card: CharacterCard) -> Data {
        let book: [String: Any] = ["entries": card.lorebook.map { e in
            ["keys": e.keys, "content": e.content, "enabled": e.enabled, "constant": e.constant] as [String: Any]
        }]
        var data: [String: Any] = [
            "name": card.name, "description": card.description, "personality": card.personality,
            "scenario": card.scenario, "first_mes": card.firstMessage, "mes_example": card.exampleMessages,
            "alternate_greetings": card.alternateGreetings, "system_prompt": card.systemPrompt,
            "post_history_instructions": card.postHistoryInstructions, "creator_notes": card.creatorNotes,
            "tags": card.tags,
        ]
        if !card.lorebook.isEmpty { data["character_book"] = book }
        let root: [String: Any] = ["spec": "chara_card_v2", "spec_version": "2.0", "data": data]
        return (try? JSONSerialization.data(withJSONObject: root, options: [.prettyPrinted, .sortedKeys])) ?? Data()
    }
}
