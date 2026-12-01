import Foundation

struct PromptMessage {
    var role: String   // "system", "user", "assistant"
    var content: String
}

enum TemplateKind { case chatml, llama3, mistral, gemma, other }

enum TextUtil {
    /// Decodes UTF-8, dropping an incomplete multi-byte character at the end.
    static func decodeStreaming(_ bytes: [UInt8]) -> String {
        var end = bytes.count
        // Walk back over continuation bytes to see if the last character is complete.
        var i = end - 1
        var cont = 0
        while i >= 0 && (bytes[i] & 0xC0) == 0x80 && cont < 3 { cont += 1; i -= 1 }
        if i >= 0 {
            let lead = bytes[i]
            let need: Int = lead >= 0xF0 ? 3 : lead >= 0xE0 ? 2 : lead >= 0xC0 ? 1 : 0
            if need > cont { end = i }
        }
        return String(decoding: bytes[0..<end], as: UTF8.self)
    }

    /// Index where the earliest stop string begins, if any.
    static func firstStop(in text: String, stops: [String]) -> String.Index? {
        var best: String.Index?
        for s in stops where !s.isEmpty {
            if let r = text.range(of: s), best == nil || r.lowerBound < best! { best = r.lowerBound }
        }
        return best
    }

    /// Hides the tail of the text if it could be the start of a stop string.
    static func holdBackPartialStop(_ text: String, stops: [String]) -> String {
        var hold = 0
        for s in stops where !s.isEmpty {
            let maxK = min(s.count - 1, text.count)
            if maxK <= 0 { continue }
            for k in stride(from: maxK, through: 1, by: -1) where text.hasSuffix(String(s.prefix(k))) {
                hold = max(hold, k)
                break
            }
        }
        return hold > 0 ? String(text.dropLast(hold)) : text
    }

    /// Cuts a reply that ran out of tokens back to its last complete sentence.
    static func trimIncomplete(_ text: String) -> String {
        let enders: Set<Character> = [".", "!", "?", "*", "\"", "”", "…", "~", ")"]
        guard let idx = text.lastIndex(where: { enders.contains($0) }) else { return text }
        let trimmed = String(text[...idx])
        return trimmed.count >= text.count / 3 ? trimmed : text
    }
}
