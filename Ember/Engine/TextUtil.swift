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

    /// Removes Qwen-style <think>…</think> sections (and an unfinished one) so they never show in the chat.
    static func stripThink(_ text: String) -> String {
        var t = text.replacingOccurrences(of: #"<think>[\s\S]*?</think>"#, with: "", options: .regularExpression)
        if let open = t.range(of: "<think>") { t = String(t[..<open.lowerBound]) } // still thinking: hide the rest
        t = t.replacingOccurrences(of: "</think>", with: "")
        // Gemma 4's thinking channel, in case it opens one anyway.
        t = t.replacingOccurrences(of: #"<\|channel>[\s\S]*?<channel\|>"#, with: "", options: .regularExpression)
        if let open = t.range(of: "<|channel>") { t = String(t[..<open.lowerBound]) }
        return t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Rewrites a reply as *actions* and "speech": every word in one or the other, marks closed, no markdown or em-dashes.
    /// Removes the app's private [bracketed] notes when the model copies them into a reply.
    /// `streaming` also hides a line that has only just opened a bracket, so a note never flashes up.
    static func stripNotes(_ text: String, streaming: Bool = false) -> String {
        var t = text.replacingOccurrences(of: #"\[(?:(?:Inner State|Scene & Time|This Turn|Others Present|Slow Burn|World Info|People|Pace|Note) \||Might relate \()(?:[^\]]*\]|[^\n]*)[ \t]*\n?"#,
                                          with: "", options: .regularExpression)
        if streaming { t = t.replacingOccurrences(of: #"(?<![^\n])\[[^\]\n]{0,30}$"#, with: "", options: .regularExpression) }
        return t == text ? text : t.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func roleplayFormat(_ text: String) -> String {
        var t = text
        for (from, to) in [("“", "\""), ("”", "\""), ("„", "\""), ("**", "*"), ("__", ""), ("`", "")] { t = t.replacingOccurrences(of: from, with: to) }
        t = t.replacingOccurrences(of: #"(?m)^\s*(#{1,6}|[-•>])\s+"#, with: "", options: .regularExpression)
        t = t.replacingOccurrences(of: #"\s*—\s*(?=["*]|$)"#, with: "...", options: .regularExpression) // cut off mid-line
        t = t.replacingOccurrences(of: #"\s*—\s*"#, with: ", ", options: .regularExpression)
        t = String(t.unicodeScalars.filter { !$0.properties.isEmojiPresentation && $0.value != 0xFE0F })
        return t.components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            .map(formatParagraph).filter { !$0.isEmpty }.joined(separator: "\n\n")
    }

    private static func formatParagraph(_ text: String) -> String {
        guard text.contains("\"") || text.contains("*") else { return text } // no marks at all: can't tell speech from action
        let anyQuotes = text.contains("\"")
        var parts: [(speech: Bool, text: String)] = []
        func add(_ speech: Bool, _ raw: String) {
            var s = raw.trimmingCharacters(in: .whitespaces)
            if !speech { while let f = s.first, ",.;:".contains(f), !s.hasPrefix("..") { s = String(s.dropFirst()).trimmingCharacters(in: .whitespaces) } }
            guard s.contains(where: { $0.isLetter || $0.isNumber || "♡~?!".contains($0) }) || s.hasPrefix("..") else { return }
            if let last = parts.last, last.speech == speech, !speech { parts[parts.count - 1].text += " " + s } else { parts.append((speech, s)) }
        }
        let chars = Array(text)
        var buffer = "", inAction = false, i = 0
        while i < chars.count {
            if chars[i] == "\"" {
                let end = chars[(i + 1)...].firstIndex(of: "\"") ?? chars.count
                let inside = String(chars[(i + 1)..<end])
                // A quoted word in narration (her "study" corner) isn't speech.
                if inAction, end < chars.count, inside.split(separator: " ").count == 1, let l = inside.last, l.isLetter {
                    buffer += "'" + inside + "'"
                } else {
                    add(!(anyQuotes || inAction), buffer); buffer = ""
                    add(true, inside.replacingOccurrences(of: "*", with: ""))
                }
                i = end + 1
            } else if chars[i] == "*" {
                // Outside asterisks: narration when the paragraph has quotes, otherwise it's the speech.
                add(!(anyQuotes || inAction), buffer); buffer = ""
                inAction.toggle(); i += 1
            } else { buffer.append(chars[i]); i += 1 }
        }
        add(!(anyQuotes || inAction), buffer)
        return parts.map { $0.speech ? "\"\($0.text)\"" : "*\($0.text)*" }.joined(separator: " ")
    }

    /// Drops the questions that end the last spoken line, even with an action after it: "sit. you coming?" *she grins*.
    /// Leaves the reply alone if nothing would be left.
    static func dropSpokenQuestion(_ text: String) -> String {
        guard let quote = text.range(of: #""[^"]*"(?=[^"]*$)"#, options: .regularExpression) else { return text }
        var line = String(text[quote].dropFirst().dropLast())
        let asked = #"(^|[.!?…~]\s+)[^.!?…~]*\?[!?]*\s*$"#
        while line.range(of: asked, options: .regularExpression) != nil {
            line = line.replacingOccurrences(of: asked, with: "$1", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        }
        let spoken = line.contains(where: \.isLetter) ? "\"" + line + "\"" : ""
        let out = text.replacingCharacters(in: quote, with: spoken)
            .replacingOccurrences(of: #"\*[ ]{2,}\*"#, with: " ", options: .regularExpression) // two actions now side by side
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return out.contains(where: \.isLetter) ? out : text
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
