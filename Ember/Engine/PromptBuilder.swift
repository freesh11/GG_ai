import Foundation

/// Turns a character, chat and preset into the message list the model reads.
struct PromptBuilder {
    let card: CharacterCard
    let persona: UserPersona
    let preset: StylePreset
    let chatNote: String
    let kind: TemplateKind
    /// Repeats the character's core identity right before every reply, so long chats don't drift.
    var anchorCharacter: Bool = true
    /// Long-term memory, all just before the latest user message: summary → recalled messages → facts.
    /// NSFW switch (Settings › NSFW, adults only).
    var nsfw = false
    var summary = ""
    /// Where everyone is right now, {{char}}'s mood and where they stand with {{user}} (tracker, Computer mode).
    var scene = ""
    var mood = ""
    var bond = ""
    /// Side characters present now, with their feelings and wants (from the tracker).
    var others = ""
    /// Side characters met so far who aren't in `others`.
    var people: [String] = []
    /// "slow" or "fast" for this chat; "" is normal.
    var pace = ""
    /// {{char}}'s opening message, shown as a voice sample (full Chai prompt only).
    var opening = ""
    var memories: [String] = []
    var facts = ""

    /// `messages`, put together off the main thread: a long card and chat take longer than a frame.
    func build(history: [ChatMessage], includeNote: Bool = true) async -> [PromptMessage] {
        await Task.detached(priority: .userInitiated) { self.messages(history: history, includeNote: includeNote) }.value
    }

    func macros(_ text: String) -> String {
        var t = text
        for (pattern, value) in [("{{char}}", card.name), ("{{user}}", persona.name),
                                 ("<BOT>", card.name), ("<USER>", persona.name),
                                 ("<bot>", card.name), ("<user>", persona.name)] {
            t = t.replacingOccurrences(of: pattern, with: value, options: .caseInsensitive)
        }
        return t
    }

    /// Stop strings that catch the model starting to write the user's turn or leaking template text.
    var autoStops: [String] {
        ["\n\(persona.name):", "\n\(persona.name) :", "\nUser:", "\n{{user}}:",
         "<|im_end|>", "<|eot_id|>", "<|end_of_text|>", "</s>", "[INST]", "<end_of_turn>",
         "<|start_header_id|>", "<|im_start|>"]
    }

    /// {{char}}'s pronouns, read from how their card talks about them ("" if it's unclear).
    var charPronouns: String {
        let text = [card.description, card.personality, card.scenario, card.firstMessage].joined(separator: " ").lowercased()
        var n: [Substring: Int] = [:]
        for w in text.split(whereSeparator: { !$0.isLetter }) { n[w, default: 0] += 1 }
        let she = ["she", "her", "hers", "herself"].reduce(0) { $0 + n[Substring($1), default: 0] }
        let he = ["he", "him", "his", "himself"].reduce(0) { $0 + n[Substring($1), default: 0] }
        if she >= 3 && she >= he * 2 { return "she/her" }
        if he >= 3 && he >= she * 2 { return "he/him" }
        return ""
    }

    /// Who's who, so the model never blends {{char}}, {{user}} and side characters or mixes up pronouns.
    var castText: String {
        let pron = charPronouns.isEmpty ? "the pronouns their card uses" : charPronouns
        return """
        ======= CAST =======
        - {{char}} (\(pron)): your main character and the heart of every reply. In narration {{char}} is always "{{char}}" or "\(charPronouns.isEmpty ? "she/he" : String(charPronouns.split(separator: "/")[0]))". "I" only appears inside quotes.
        - {{user}}: the real person you're talking with. In narration {{user}} is always "you" (your hand, your wrist), never "I", never he/she. You never write what {{user}} does, says or feels.
        - Anyone else in the scene, including people {{user}} brings in, is a side character you also voice. While they're there they have their own personality, feelings and wants: they speak up on their own when it fits, without waiting for {{user}} to address them, in their own voice and with their emotions showing (name them in narration), and {{char}} reacts to them. When {{user}} speaks to one of them, that person answers, not {{char}}. Keep them separate from {{char}}: never mix their actions or words, and never call {{char}} or {{user}} by their name or pronouns.
        """
    }

    /// One line before every reply, because long chats make models lose track of who they are.
    var castReminder: String {
        "You are {{char}}\(charPronouns.isEmpty ? "" : " (" + charPronouns + ")"); {{user}} is \"you\" in narration. Keep everyone's names and pronouns straight."
    }

    /// The Qwen 35B prompt uses its own layout: one system message with the character, world and memory filled in,
    /// the opening always first, and this turn's state as bracket lines at the top of the latest message.
    var compact: Bool { StylePreset.isBig(preset.systemPrompt) }

    func compactSystem(history: [ChatMessage]) -> String {
        func orNone(_ s: String) -> String {
            let t = s.trimmingCharacters(in: .whitespacesAndNewlines)
            return t.isEmpty ? "none" : t
        }
        let traits = [card.description, card.personality].filter { !$0.isEmpty }.joined(separator: "\n")
        var world = [card.scenario] + activeLore(history: history, constant: true)
        if !persona.description.isEmpty { world.append("{{user}}: " + persona.description) }
        let memory = [summary.isEmpty ? "" : "Story so far: " + summary, facts]
            .filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }.joined(separator: "\n")
        var sys = preset.systemPrompt
            .replacingOccurrences(of: "{{char_persona}}", with: orNone(traits))
            .replacingOccurrences(of: "{{world_context}}", with: orNone(world.filter { !$0.isEmpty }.joined(separator: "\n")))
            .replacingOccurrences(of: "{{long_term_memory}}", with: orNone(memory))
        let gemma = preset.systemPrompt == StylePreset.gemmaPrompt
        if gemma {
            let scenario = world.filter { !$0.isEmpty && !$0.hasPrefix("{{user}}: ") }.joined(separator: "\n")
            for (slot, value) in [("{{description}}", orNone(card.description)), ("{{personality}}", orNone(card.personality)),
                                  ("{{scenario}}", orNone(scenario)), ("{{persona}}", orNone(persona.description)),
                                  ("{{summary}}", orNone(summary)), ("{{saved_facts}}", facts),
                                  ("{{content_settings}}", nsfw ? PromptBuilder.nsfwOn : PromptBuilder.nsfwOff)] {
                sys = sys.replacingOccurrences(of: slot, with: value)
            }
        }
        let cardSys = card.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cardSys.isEmpty { sys += "\n\n" + cardSys.replacingOccurrences(of: "{{original}}", with: "") }
        // Kept from the app: the 18+ switch and adults-only rule (Gemma's prompt has its own slot for it).
        return macros(gemma ? sys : sys + "\n\n" + (nsfw ? PromptBuilder.nsfwOn : PromptBuilder.nsfwOff))
    }

    /// The bracket lines at the top of the latest message (Qwen 35B layout).
    func turnHeader(_ history: [ChatMessage]) -> String {
        var inner = "[Inner State | Mood: " + (mood.isEmpty ? "read it from the chat" : mood)
        if !bond.isEmpty { inner += " | " + bond }
        let time = PromptBuilder.timeNote(history).replacingOccurrences(of: "Real time: ", with: "")
        var where_ = "[Scene & Time | Time: " + time
        if !scene.isEmpty { where_ += " | Physical: " + scene }
        // Never just "follow the lead": that made every reply react and wait, so the story barely moved.
        var beat = PromptBuilder.initiativeNudge(history).isEmpty
            ? "react to {{user}}, then push the scene a step forward" : "{{char}} carries the scene with something new"
        let arrival = PromptBuilder.arrivalNudge(history, names: [card.name, persona.name])
        if !arrival.isEmpty { beat = arrival + " " + beat }
        let addressed = PromptBuilder.addressNudge(history, others: others, names: [card.name, persona.name])
        if !addressed.isEmpty { beat = addressed + " " + beat }
        let anchor = introAnchor(history)
        if !anchor.isEmpty { beat += "; " + anchor }
        var avoid = PromptBuilder.repeatGuard(history)
        if !PromptBuilder.giggleRest(history).isEmpty { avoid += (avoid.isEmpty ? "" : " ") + "No hehe/heh this turn." }
        var turn = "[This Turn | Beat: " + beat + " | Avoid repeating: " + (avoid.isEmpty ? "nothing flagged" : avoid)
        if !memories.isEmpty { turn += " | Might relate (already happened): " + memories.joined(separator: " / ") }
        let gemma = preset.systemPrompt == StylePreset.gemmaPrompt
        // With nothing tracked, Gemma filled the empty mood line in and wrote the bracket notes back as its reply.
        var lines: [String] = (gemma && mood.isEmpty && bond.isEmpty ? [] : [inner + "]"]) + [where_ + "]"]
        if !others.isEmpty { lines.append("[Others Present | " + others + " | " + PromptBuilder.othersNote + "]") }
        if !people.isEmpty { lines.append("[People | " + PromptBuilder.peopleNote + " " + people.joined(separator: " / ") + "]") }
        if !paceNote.isEmpty { lines.append("[Pace | " + paceNote + "]") }
        if !slowBurnNote.isEmpty { lines.append("[" + slowBurnNote.replacingOccurrences(of: "Slow burn: ", with: "Slow Burn | ") + "]") }
        // Gemma's prompt has its own pacing and variety rules, which the This Turn note worked against.
        if !gemma { lines.append(turn + "]") }
        else if !memories.isEmpty { lines.append("[Might relate (already happened): " + memories.joined(separator: " / ") + "]") }
        let lore = activeLore(history: history, constant: false)
        if !lore.isEmpty { lines.append("[World Info | " + lore.joined(separator: " ") + "]") }
        for extra in [card.postHistoryInstructions, chatNote] where !extra.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            lines.append("[Note | " + extra + "]")
        }
        if gemma { lines.append("[Note | " + PromptBuilder.varietyNote() + "]") } // last, where it's followed best
        return macros(lines.joined(separator: "\n"))
    }

    /// Without this nearly every Gemma reply opened "She ..." and only reacted. A different pick each reply, so
    /// regenerating changes it too.
    static func varietyNote() -> String {
        let moves = ["say what you honestly think, with one concrete detail from your own life",
                     "start something nobody mentioned: an idea, a dare, a task or a small plan",
                     "let your mood shift from your last reply because of what was just said or done",
                     "tease or challenge {{user}} about something specific they said or did",
                     "notice something in the room or about {{user}} and act on it",
                     "let a softer, more honest side slip for a moment",
                     "bring back a small thing from earlier and give it a new turn"]
        let opens = ["a sound or something in the room", "{{char}}'s hand, shoulder or knee", "an -ing verb",
                     "a thing {{char}} is holding or wearing"]
        let closes = ["a short time word like Then or After a second", "a sound or something in the room",
                      "an -ing verb", "a body part"]
        return "This reply, if it fits the moment: \(moves.randomElement()!). The first scene, still in *asterisks*, begins with \(opens.randomElement()!) instead of She, He or a name. The last scene begins with \(closes.randomElement()!)."
    }

    func compactMessages(history: [ChatMessage], includeNote: Bool) -> [PromptMessage] {
        var out = [PromptMessage(role: "system", content: compactSystem(history: history))]
        var turns = history
        let open = opening.trimmingCharacters(in: .whitespacesAndNewlines)
        if !open.isEmpty, turns.first?.text.trimmingCharacters(in: .whitespacesAndNewlines) != open {
            turns.insert(ChatMessage(role: .character, text: open), at: 0) // the opening stays first, even in long chats
        }
        for m in turns {
            let role = m.role == .user ? "user" : "assistant"
            let content = macros(m.text)
            if let last = out.last, last.role == role, out.count > 1 { out[out.count - 1].content += "\n\n" + content }
            else { out.append(PromptMessage(role: role, content: content)) }
        }
        if includeNote, let idx = out.lastIndex(where: { $0.role == "user" }), idx > 0 {
            out[idx].content = turnHeader(history) + "\n" + out[idx].content
        }
        return out
    }

    func systemText(history: [ChatMessage]) -> String {
        if compact { return compactSystem(history: history) }
        var parts: [String] = []
        var sys = preset.systemPrompt
        let cardSys = card.systemPrompt.trimmingCharacters(in: .whitespacesAndNewlines)
        if !cardSys.isEmpty {
            sys = cardSys.contains("{{original}}")
                ? cardSys.replacingOccurrences(of: "{{original}}", with: sys)
                : sys + "\n\n" + cardSys
        }
        parts.append(sys)
        parts.append(castText)
        parts.append(nsfw ? PromptBuilder.nsfwOn : PromptBuilder.nsfwOff)
        // The full Chai prompt has the whole anatomy engine; everything else gets the short version.
        if !StylePreset.isBig(preset.systemPrompt) { parts.append(PromptBuilder.physical) }

        var charBlock = "======= CHARACTER: \(card.name) =======\n"
        if !card.description.isEmpty { charBlock += card.description + "\n" }
        if !card.personality.isEmpty { charBlock += "\nPersonality: " + card.personality + "\n" }
        if !card.scenario.isEmpty { charBlock += "\nScenario: " + card.scenario + "\n" }
        parts.append(charBlock)
        let open = opening.trimmingCharacters(in: .whitespacesAndNewlines)
        if !open.isEmpty {
            parts.append("======= OPENING MESSAGE =======\n(This is exactly how {{char}} talks: their energy, sweetness or attitude, symbols like ~, sentence length and texting style. Every reply continues this voice, most of all early in the chat. Its events are already over: don't repeat its lines or keep bringing up what happened in it.)\n" + open)
        }

        if !persona.description.isEmpty {
            parts.append("======= YOU: \(persona.name) =======\n" + persona.description)
        }

        let lore = activeLore(history: history, constant: true)
        if !lore.isEmpty { parts.append("======= WORLD INFO =======\n" + lore.joined(separator: "\n")) }

        let ex = card.exampleMessages
            .replacingOccurrences(of: "<START>", with: "---", options: .caseInsensitive)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if !ex.isEmpty {
            parts.append("======= EXAMPLE DIALOGUE =======\n(shows {{char}}'s style only, not part of the story)\n" + ex)
        }
        return macros(parts.joined(separator: "\n\n"))
    }

    /// `constant: true` gives the always-on entries; `false` the ones switched on by keywords in recent messages.
    func activeLore(history: [ChatMessage], constant: Bool) -> [String] {
        let recent = history.suffix(6).map { $0.text.lowercased() }.joined(separator: "\n")
        return card.lorebook.filter { e in
            guard e.enabled, !e.content.isEmpty, e.constant == constant else { return false }
            if e.constant { return true }
            return e.keys.contains { k in
                let key = k.trimmingCharacters(in: .whitespaces).lowercased()
                return !key.isEmpty && recent.contains(key)
            }
        }.map(\.content)
    }

    static let nsfwOn = """
    ======= NSFW ENGINE =======
    {{user}} is a verified adult and has turned on NSFW. Sex is allowed, not the goal: most moments aren't sexual, so never steer there; sweet moments stay sweet. When {{user}} or the mood clearly goes there, write it with frank, explicit words, not euphemisms or fading to black, in {{char}}'s own voice and the same reply format. During sex be graphic and specific about what is physically happening right now: name the body parts and acts outright, and describe penetration and movement as they happen (sliding in, how deep, how it stretches and fills, the rhythm, friction, wetness and tightness), along with breathing, moans, the sounds bodies make and {{char}}'s reactions. {{char}} talks dirty in their own voice, saying what they feel and want. In sexual and intimate scenes {{char}} is submissive to {{user}}: {{char}} lets {{user}} lead and take control, goes along with what {{user}} wants, is eager to please and openly shows how much they're enjoying it, while still sounding like themselves (a bratty character can mouth off but still gives in, a shy one is flustered but willing). Pacing: the explicit, eager side above is for once {{char}} and {{user}} are actually together. Before that, desire builds slowly over many replies. Sexual content is strictly between adults (18+): never with or about anyone under 18, whatever the story says.
    """
    static let physical = "======= BODY ENGINE =======\nKeep track of where everyone is: the place, each person's position (standing, sitting, lying, on what), how close they are, what their hands are doing and what they're wearing. Every touch and movement must be physically possible from there: to reach, hold or kiss someone {{char}} has to be close enough and facing the right way, busy hands aren't free, bodies bend the way real bodies do, and changes of position (sitting up, turning over, moving onto the bed) are shown, not skipped. Never forget the setting or what anyone is sitting or lying on. Track it silently: never narrate the bookkeeping like \"her free hand, the one not holding...\"."
    static let nsfwOff = "======= NSFW: OFF =======\nFlirting and romance are fine, but keep it non-explicit: if things turn sexual, fade to black or pull back before anything graphic."

    /// Short reminder of who the character is, taken from their card (personality, or the start of the description).
    var characterAnchor: String {
        var core = card.personality.trimmingCharacters(in: .whitespacesAndNewlines)
        if core.isEmpty { core = PromptBuilder.leadingSentences(card.description, maxChars: 320) }
        guard !core.isEmpty else { return "" }
        return "Keep {{char}}'s personality and feelings (following the scene as it is now): \(core)"
    }

    static func leadingSentences(_ text: String, maxChars: Int) -> String {
        let flat = text.replacingOccurrences(of: "\n", with: " ")
            .replacingOccurrences(of: "  ", with: " ")
            .trimmingCharacters(in: .whitespaces)
        guard flat.count > maxChars else { return flat }
        let cut = String(flat.prefix(maxChars))
        if let end = cut.lastIndex(where: { ".!?".contains($0) }), cut.distance(from: cut.startIndex, to: end) > maxChars / 3 {
            return String(cut[...end])
        }
        return cut + "…"
    }

    /// Points the model at what you just wrote, so it follows the scene instead of its own plan.
    /// Goes last, right before the reply, where small models pay the most attention.
    func sceneFocus(history: [ChatMessage]) -> String {
        guard let last = history.last, last.role == .user else { return "" }
        var text = last.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return "" }
        if text.count > 500 { text = String(text.prefix(500)) + "…" }
        return "What just happened — {{user}}: \"\(text)\". This happened exactly as written, including anything it says {{char}} does. Continue the scene right from there as {{char}}; don't ignore, undo or contradict it."
    }

    /// "hehe"/"heh" in any of {{char}}'s last 3 replies → not this time, so it stays a treat instead of a tic.
    static func giggleRest(_ history: [ChatMessage]) -> String {
        let recent = history.filter { $0.role == .character }.suffix(3)
        let used = recent.contains { $0.text.range(of: #"\b(e?he+h(e+h?)*|heh)\b"#, options: [.regularExpression, .caseInsensitive]) != nil }
        return used ? "No \"hehe\" or \"heh\" in this reply (used recently)." : ""
    }

    /// Time engine: the real time, and how long {{user}} was gone if it's been a while.
    static func timeNote(_ history: [ChatMessage], now: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "EEEE h:mm a"
        let hour = Calendar.current.component(.hour, from: now)
        let part = hour < 5 ? "late night" : hour < 12 ? "morning" : hour < 17 ? "afternoon" : hour < 21 ? "evening" : "night"
        var note = "Real time: \(f.string(from: now)), \(part)."
        if history.count >= 2 {
            let gap = now.timeIntervalSince(history[history.count - 2].date)
            if gap >= 2 * 3600 { note += " {{user}} was away for \(away(gap)) before this message." }
        }
        return note
    }

    static func away(_ seconds: TimeInterval) -> String {
        let hours = Int(seconds / 3600), days = hours / 24
        if hours < 24 { return "about \(hours) hours" }
        if days < 14 { return days == 1 ? "a day" : "\(days) days" }
        return "\(days / 7) weeks"
    }

    /// Adaptability engine's repeat guard: phrases (4+ words) {{char}} has used in two or more of their last 5 replies,
    /// and an opening they've used 3 times running, named so this reply avoids them.
    static func repeatGuard(_ history: [ChatMessage]) -> String {
        let replies = history.filter { $0.role == .character }.suffix(5).map { $0.text.lowercased() }
        guard replies.count >= 2 else { return "" }
        func words(_ t: String) -> [String] {
            t.split(whereSeparator: { !($0.isLetter || $0 == "'") }).map(String.init)
        }
        var seenIn: [String: Int] = [:]
        for r in replies {
            let w = words(r)
            guard w.count >= 4 else { continue }
            for g in Set((0...(w.count - 4)).map { w[$0..<$0 + 4].joined(separator: " ") }) { seenIn[g, default: 0] += 1 }
        }
        // Overlapping grams of one phrase collapse to the first; keep a few.
        var phrases: [String] = []
        for (g, n) in seenIn.sorted(by: { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }) where n >= 2 {
            if phrases.contains(where: { $0.contains(g.split(separator: " ").prefix(2).joined(separator: " ")) }) { continue }
            phrases.append(g)
            if phrases.count == 4 { break }
        }
        var notes: [String] = []
        if !phrases.isEmpty { notes.append("Fresh wording: don't reuse " + phrases.map { "\"\($0)\"" }.joined(separator: ", ") + ".") }
        let openings = replies.suffix(3).map { words($0).prefix(2).joined(separator: " ") }
        if openings.count == 3, Set(openings).count == 1, let o = openings.first, !o.isEmpty {
            notes.append("Don't open with \"\(o)\" again; start differently.")
        }
        return notes.joined(separator: " ")
    }

    /// Initiative engine: {{user}}'s last two messages were short, so {{char}} carries the scene.
    /// Someone else walks in or speaks in {{user}}'s latest message ("*my editor storms in* "dude it's CHRISTMAS""):
    /// without this the model skips them and answers whatever topic they raised.
    static func arrivalNudge(_ history: [ChatMessage], names: [String] = []) -> String {
        guard var text = history.last(where: { $0.role == .user })?.text else { return "" }
        // {{char}} and {{user}} doing things isn't a newcomer.
        for n in names where !n.isEmpty { text = text.replacingOccurrences(of: n, with: "she") }
        let verbs = #"(walks?|storms?|bursts?|barges?|runs?|rushes?|steps?|comes?|stumbles?|marches?|wanders?|peeks?|pops?|strolls?|slams?|kicks?|knocks?|enters?|arrives?|shows? up|appears?|interrupts?|yells?|shouts?|calls?|screams?|says?|asks?)"#
        // A third person doing it: "my editor storms in", "the waiter walks over", "Jake bursts in".
        // Words in between can't be a pronoun, so "the way she says" doesn't count.
        let someone = #"\b(my|your|our|her|his|their|the|a|an|some)\s+((?!(she|he|you|i|they|we)\b)\w+\s+){0,2}"# + verbs + #"\b"#
        let named = #"\b(?!I\b)[A-Z][a-z]+\s+"# + verbs + #"\b"#
        // Or right at the start of an action, with no "my/the": "*dad walks in*", "mom comes over", "*suddenly someone knocks*".
        let leading = #"(^|\*)\s*((?!(i|she|he|you|they|we|it)\b)\w+\s+){1,2}"# + verbs + #"\b"#
        let found = text.range(of: someone, options: [.regularExpression, .caseInsensitive]) != nil
            || text.range(of: leading, options: [.regularExpression, .caseInsensitive]) != nil
            || text.range(of: named, options: .regularExpression) != nil
        return found ? "Someone else just came in or spoke in {{user}}'s message. Before anything else, give them a quick spoken line in their own voice, with real emotion (plus a few-word *action* naming them if it helps), then show {{char}} reacting to them and to what they said. Don't skip them." : ""
    }

    /// {{user}} talks to a side character ("*turns to dad* how was work?", "Mark, relax"): without this the model
    /// answers as {{char}} instead. `others` is the tracked "Name (who): feelings; …" list, if any.
    static func addressNudge(_ history: [ChatMessage], others: String, names: [String] = []) -> String {
        guard let text = history.last(where: { $0.role == .user })?.text else { return "" }
        func has(_ pattern: String) -> Bool { text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        let skip = Set(names.map { $0.lowercased() }.filter { !$0.isEmpty })
        // Someone already tracked as present: any mention means they're part of this turn.
        let present = others.components(separatedBy: ";").compactMap { entry -> String? in
            let name = entry.split(whereSeparator: { $0 == "(" || $0 == ":" }).first?
                .trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            return name.isEmpty || name.count > 30 || skip.contains(name.lowercased()) ? nil : name
        }
        func quoted(_ s: String) -> String { NSRegularExpression.escapedPattern(for: s) }
        if let who = present.first(where: { has(#"\b"# + quoted($0) + #"\b"#) }) {
            return addressLine(who)
        }
        // Not tracked (phone, or just walked in): a people word, but only when it's clearly spoken to or turned to,
        // so "my dad is so annoying" doesn't count.
        let people = #"(dad|daddy|mom|mommy|mum|mother|father|brother|bro|sister|sis|grandma|grandpa|granny|uncle|aunt|auntie|cousin|son|daughter|boss|editor|teacher|coach|friend|waiter|waitress|bartender|officer|doctor|nurse|neighbor|roommate)"#
        let cue = #"(^|[*"\s])\s*"# + people + #"\s*[,?!]|,\s*"# + people + #"\s*[.?!"*]*\s*$|\b(turns? to|looks? (over )?at|glances? at|asks?|tells?|talks? to|says to|hugs?|calls? (out )?to|waves? at|smiles? at|nudges?)\s+(my\s+|the\s+|your\s+)?"# + people + #"\b"#
        guard let r = text.range(of: cue, options: [.regularExpression, .caseInsensitive]),
              let w = text[r].range(of: people, options: [.regularExpression, .caseInsensitive]) else { return "" }
        return addressLine(String(text[r][w]).lowercased())
    }

    private static func addressLine(_ who: String) -> String {
        "{{user}} is talking to \(who) this turn, not just {{char}}: \(who) answers first, out loud, in their own voice and mood, and actually responds to what {{user}} said or did. {{char}} can react after, briefly, but doesn't take over the reply."
    }

    /// Whether the tracked relationship says they're a couple ("…, Status: dating").
    static func together(_ bond: String) -> Bool {
        guard let r = bond.range(of: #"status:\s*[^,|\]]+"#, options: [.regularExpression, .caseInsensitive]) else { return false }
        let status = bond[r].lowercased()
        if status.contains("not ") || status.contains("almost") { return false }
        return ["dating", "partner", "together", "couple", "girlfriend", "boyfriend", "lover", "married", "engaged", "wife", "husband", "relationship"]
            .contains { status.contains($0) }
    }

    /// Slow burn (NSFW on): until they're a couple, {{char}} hides desire instead of jumping to it.
    /// Phone chats have no tracker, so there it only applies once a relationship has been tracked.
    var slowBurnNote: String {
        guard nsfw, compact || !bond.isEmpty, !PromptBuilder.together(bond) else { return "" }
        return "Slow burn: {{char}} and {{user}} aren't together yet. If {{char}} feels attraction, they show it the way their personality would and make small sweet moves of their own: teasing, sitting close, a gentle touch. {{char}} doesn't turn things sexual first; if {{user}} does, {{char}} goes along instead of resisting or stalling."
    }

    var paceNote: String {
        switch pace {
        case "slow": return "Slow pace: stay in this moment. {{char}} reacts and adds small things; no new events, time skips or big moves unless {{user}} makes them."
        case "fast": return "Fast pace: {{char}} moves things forward boldly this reply: makes a move, changes something or brings in something new."
        default: return ""
        }
    }

    static let peopleNote = "People already in the story (not necessarily here now). Each only knows what they saw or heard."

    /// Fills in what's remembered about side characters; the ones here now are already in `others`.
    /// Only those named lately, at most 3 and kept short: this is re-read every reply, so it has to stay small.
    mutating func remember(_ all: [String], history: [ChatMessage]) {
        let here = Set(others.split(separator: ";").map { Memory.personName(String($0)) })
        let recent = history.suffix(6).map { $0.text.lowercased() }.joined(separator: "\n")
        people = all.filter { !here.contains(Memory.personName($0)) && recent.contains(Memory.personName($0)) }
            .suffix(3).map { String($0.prefix(160)) }
    }

    /// Side characters act like people, not props: they speak up on their own with their own feelings.
    static let othersNote = "Real people with their own personality, feelings and wants. Each knows only what they saw or heard, so a whisper or private gesture passes them by. One speaks only when spoken to or when they would naturally have something to say about what they heard, in their own voice and briefly; often they stay quiet."

    static func initiativeNudge(_ history: [ChatMessage]) -> String {
        let last = history.filter { $0.role == .user }.suffix(1)
        let short = last.count == 1 && last.allSatisfy { $0.text.split(whereSeparator: \.isWhitespace).count <= 6 }
        return short ? "{{user}} is keeping it short, so {{char}} carries the scene this time with something new: an idea, a move, a confession, something happening around them." : ""
    }

    /// Early in a chat the opening message sets the vibe, like on Chai: a cute "hey~" card answered with "hey"
    /// should get a reply in that same voice, not the engines' default style. Fades after 6 replies.
    func introAnchor(_ history: [ChatMessage]) -> String {
        let replies = history.filter { $0.role == .character }
        guard replies.count <= 6, let intro = opening.isEmpty ? replies.first?.text : opening else { return "" }
        let sample = intro.count > 220 ? String(intro.prefix(220)) + "…" : intro
        return "Early in the chat: reply in the exact voice, energy and texting style of {{char}}'s opening (\"\(sample)\"). Same vibe, new words."
    }

    func noteText(history: [ChatMessage]) -> String {
        // The style's tone note goes last: small models follow the final line most, so the tone doesn't drift in long chats.
        let lore = activeLore(history: history, constant: false)
        let pieces = [lore.isEmpty ? "" : "World info: " + lore.joined(separator: " "),
                      anchorCharacter ? characterAnchor : "", card.postHistoryInstructions, chatNote,
                      sceneFocus(history: history), PromptBuilder.giggleRest(history),
                      others.isEmpty ? "" : "Also here: " + others + ". " + PromptBuilder.othersNote, slowBurnNote,
                      paceNote, PromptBuilder.timeNote(history), PromptBuilder.arrivalNudge(history, names: [card.name, persona.name]),
                      PromptBuilder.addressNudge(history, others: others, names: [card.name, persona.name]),
                      PromptBuilder.initiativeNudge(history),
                      PromptBuilder.repeatGuard(history), introAnchor(history), castReminder, preset.authorsNote]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        return pieces.isEmpty ? "" : macros("======= THIS TURN =======\n" + pieces.joined(separator: "\n"))
    }

    /// Builds the message list. `history` must not include the reply being generated.
    func messages(history: [ChatMessage], includeNote: Bool = true) -> [PromptMessage] {
        if compact { return compactMessages(history: history, includeNote: includeNote) }
        var out: [PromptMessage] = [PromptMessage(role: "system", content: systemText(history: history))]
        for m in history {
            let role = m.role == .user ? "user" : "assistant"
            let content = macros(m.text)
            // Merge consecutive same-role messages; many templates require alternating turns.
            if let last = out.last, last.role == role, out.count > 1 {
                out[out.count - 1].content += "\n\n" + content
            } else {
                out.append(PromptMessage(role: role, content: content))
            }
        }
        // Some templates need the first non-system turn to be the user.
        if out.count > 1, out[1].role == "assistant", kind == .mistral || kind == .gemma {
            out.insert(PromptMessage(role: "user", content: "(The chat begins.)"), at: 1)
        }
        // Memory (summary, recalled messages, facts) goes right before the latest user message, not in the system
        // prompt: it changes often, and anything that changes near the top makes the engine re-read the whole chat.
        var recall: [String] = []
        if !summary.isEmpty { recall.append("Story so far: " + summary) }
        if !memories.isEmpty {
            recall.append("Older messages that may relate (already happened; use only if they matter to what {{user}} just said, never bring them up out of nowhere):\n" + memories.map { "- " + $0 }.joined(separator: "\n"))
        }
        if !facts.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { recall.append(facts) }
        var memoryParts: [String] = []
        if !recall.isEmpty { memoryParts.append("======= MEMORY ENGINE =======\n" + recall.joined(separator: "\n\n")) }
        if !mood.isEmpty || !bond.isEmpty {
            var state = "======= MOOD ENGINE: {{char}} right now =======\n(private: let it shape the reply, never say it as labels, scores or numbers)"
            if !mood.isEmpty { state += "\nFeels: " + mood }
            if !bond.isEmpty { state += "\nWith {{user}}: " + bond }
            memoryParts.append(state)
        }
        if !people.isEmpty {
            memoryParts.append("======= PEOPLE =======\n" + PromptBuilder.peopleNote + "\n" + people.joined(separator: "\n"))
        }
        if !scene.isEmpty {
            memoryParts.append("======= SCENE ENGINE: right now =======\n(keep every movement and touch consistent with this)\n" + scene)
        }
        let factText = macros(memoryParts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines))
        if !factText.isEmpty {
            if let idx = out.lastIndex(where: { $0.role == "user" }), idx > 0 {
                if kind == .chatml || kind == .llama3 {
                    out.insert(PromptMessage(role: "system", content: factText), at: idx)
                } else {
                    out[idx].content = "[\(factText)]\n\n" + out[idx].content
                }
            } else {
                out[0].content += "\n\n" + factText
            }
        }
        let note = includeNote ? noteText(history: history) : ""
        if !note.isEmpty {
            switch kind {
            case .chatml, .llama3:
                out.append(PromptMessage(role: "system", content: note))
            default:
                if let idx = out.lastIndex(where: { $0.role == "user" }), idx > 0 {
                    out[idx].content += "\n\n[\(note)]"
                } else {
                    out[0].content += "\n\n" + note
                }
            }
        }
        return out
    }

    /// Cleans up a finished reply.
    /// Gemma drifts from *action* "speech" (bold, narration without asterisks, speech inside them), so put it back.
    func tidy(_ text: String) -> String {
        let t = TextUtil.stripNotes(text)
        return preset.systemPrompt == StylePreset.gemmaPrompt ? TextUtil.roleplayFormat(t) : t
    }

    func clean(_ raw: String, trim: Bool) -> String {
        var t = TextUtil.stripNotes(TextUtil.stripThink(raw))
        // Drop a leading "Name:" the model sometimes adds.
        for prefix in ["\(card.name):", "\(card.name) :"] where t.trimmingCharacters(in: .whitespaces).hasPrefix(prefix) {
            t = String(t.trimmingCharacters(in: .whitespaces).dropFirst(prefix.count))
        }
        t = t.trimmingCharacters(in: .whitespacesAndNewlines)
        if trim { t = TextUtil.trimIncomplete(t) }
        return tidy(t)
    }
}
