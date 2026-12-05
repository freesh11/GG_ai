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

    /// Logic engine: the reply after the model's private <logic> check, or nil while it's still checking.
    static func afterLogic(_ text: String) -> String? {
        guard let close = text.range(of: "</logic>") else { return nil }
        return String(text[close.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// The finished reply without its <logic> check. If the check was never closed, drop it up to the first line
    /// that starts like a reply (an *action* or "speech").
    static func stripLogic(_ text: String) -> String {
        if let after = afterLogic(text) { return after }
        let lines = text.replacingOccurrences(of: "<logic>", with: "").components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { $0.hasPrefix("*") || $0.hasPrefix("\"") }) else { return "" }
        return lines[start...].joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Chai style: a reply never ends on a question to the user. Drops the final sentence if it's a question,
    /// keeping the quote and action marks balanced; leaves the reply alone if little would be left.
    static func dropClosingQuestion(_ text: String) -> String {
        let closers: Set<Character> = ["\"", "”", "*", ")", " ", "\n"]
        var core = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var tail = ""
        while let last = core.last, closers.contains(last) { tail = String(last) + tail; core.removeLast() }
        while let last = core.last, "!?".contains(last), core.hasSuffix("?") || core.dropLast().hasSuffix("?") {
            if last == "?" { break }
            core.removeLast() // "?!" → "?"
        }
        guard core.hasSuffix("?") else { return text }
        let body = core.dropLast()
        let bounds: Set<Character> = [".", "!", "?", "…", "*", "\"", "“", "”", "\n"]
        guard let b = body.lastIndex(where: { bounds.contains($0) }) else { return text }
        let mark = body[b]
        var kept: String
        if mark == "“" || (mark == "\"" && body[..<b].filter { $0 == "\"" }.count % 2 == 0) {
            // The whole quote is the question: drop it with its quote marks.
            kept = String(body[..<b]).trimmingCharacters(in: .whitespaces)
        } else if mark == "*" && body[..<b].filter { $0 == "*" }.count % 2 == 0 {
            return text // a question inside an action beat; leave it
        } else {
            let keepsMark = mark != "\n"
            kept = String(body[...b]).trimmingCharacters(in: .whitespaces)
            if !keepsMark { kept = kept.trimmingCharacters(in: .whitespacesAndNewlines) }
            kept += tail.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        kept = kept.trimmingCharacters(in: .whitespacesAndNewlines)
        return kept.count >= text.count * 2 / 5 && kept.contains(where: \.isLetter) ? kept : text
    }

    /// Cuts a reply that ran out of tokens back to its last complete sentence.
    static func trimIncomplete(_ text: String) -> String {
        let enders: Set<Character> = [".", "!", "?", "*", "\"", "”", "…", "~", ")"]
        guard let idx = text.lastIndex(where: { enders.contains($0) }) else { return text }
        let trimmed = String(text[...idx])
        return trimmed.count >= text.count / 3 ? trimmed : text
    }
}
