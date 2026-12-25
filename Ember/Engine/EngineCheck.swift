import Foundation

/// "--enginechk" typed in a chat: a tree of every prompt engine, whether it's wired into this chat's prompt right now,
/// plus a live test of the parts that run on their own (memory vectors, the PC's notes model, trackers).
/// Nothing is sent to the character, and the chat model itself isn't run (that would cost its prompt cache).
@MainActor
enum EngineCheck {
    static func isCommand(_ text: String) -> Bool {
        // iOS turns "--" into a dash while you type, so any dash form works.
        let t = text.lowercased().replacingOccurrences(of: "—", with: "--").replacingOccurrences(of: "–", with: "--")
        return t == "--enginechk"
    }

    enum State: String { case ok = "✅", warn = "⚠️", fail = "❌", off = "⚪️" }

    struct Node {
        var state: State
        var name: String
        var detail = ""
        var children: [Node] = []
    }

    static func run(card: CharacterCard, chat: Chat, store: DataStore, models: ModelManager) async -> String {
        let settings = store.settings
        let onPC = settings.computer.enabled
        var nodes: [Node] = []

        // The chat model: reachable, and which one.
        let engine = try? await ChatController.activeEngine(store: store, models: models)
        let remote = engine as? RemoteEngine
        let modelName = remote?.currentModel ?? (engine == nil ? "not loaded" : "on this phone")
        nodes.append(Node(state: engine == nil ? .fail : .ok, name: "Chat model",
                          detail: engine == nil ? (onPC ? "can't reach your PC" : "no model loaded")
                                                : (onPC ? modelName + " · on your PC" : modelName),
                          children: (remote?.lastTiming ?? "").isEmpty ? [] : [Node(state: .ok, name: "Last reply", detail: remote!.lastTiming)]))

        // Build this chat's prompt exactly the way the next reply will.
        let preset = settings.preset(chat.presetID ?? card.presetID, model: remote?.currentModel ?? "")
        let full = StylePreset.isBig(preset.systemPrompt)
        var builder = PromptBuilder(card: card, persona: settings.persona, preset: preset, chatNote: chat.authorsNote,
                                    kind: engine?.templateKind(override: settings.generation.templateOverride) ?? .chatml,
                                    anchorCharacter: settings.generation.characterAnchor)
        builder.nsfw = settings.nsfw
        if full { builder.opening = chat.messages.first(where: { $0.role == .character })?.text ?? card.firstMessage }
        let mem = MemoryKeeper.shared.memory(for: chat)
        let memoryOn = settings.generation.memory
        if memoryOn {
            builder.summary = mem.summary
            builder.facts = mem.facts.text
            if let after = mem.sceneAfter, chat.messages.contains(where: { $0.id == after }) {
                builder.scene = mem.scene ?? ""
                builder.mood = mem.mood ?? ""
                builder.bond = mem.bond ?? ""
            }
        }
        let history = chat.messages.last?.role == .user ? chat.messages
            : chat.messages + [ChatMessage(role: .user, text: "(your next message)")]
        let prompt = builder.messages(history: history).map(\.content).joined(separator: "\n")
        func has(_ marker: String) -> Bool { prompt.contains(builder.macros(marker)) }
        func wired(_ header: String) -> Bool { has("======= " + header) }
        let guardNote = PromptBuilder.repeatGuard(history)
        let rest = PromptBuilder.giggleRest(history)
        let nudge = !PromptBuilder.initiativeNudge(history).isEmpty
        func tracked(_ marker: String) -> [Node] {
            if !onPC || !memoryOn {
                return [Node(state: .off, name: "Mood & relationship tracker", detail: !memoryOn ? "turn on Long-term memory" : "needs Computer mode")]
            }
            if builder.mood.isEmpty && builder.bond.isEmpty {
                return [Node(state: .warn, name: "Mood & relationship tracker", detail: "nothing yet (updates after each reply)")]
            }
            return [Node(state: has(marker) ? .ok : .fail, name: "Feels", detail: builder.mood),
                    Node(state: .ok, name: "With \(settings.persona.name)", detail: builder.bond)]
        }

        if full {
            // Qwen 35B: the test prompt's sections.
            func part(_ name: String, _ marker: String, _ detail: String = "") -> Node {
                Node(state: has(marker) ? .ok : .fail, name: name, detail: has(marker) ? detail : "missing from the prompt")
            }
            if preset.systemPrompt == StylePreset.gemmaPrompt {
                nodes.append(part("Gemma prompt", "## How {{char}} replies",
                                  "personality read from the card: " + Personality(card: card, opening: builder.opening, pronouns: builder.charPronouns).manner.map { String($0.prefix { $0 != ":" }) }.joined(separator: "; ")))
                var rules = part("Plain text", "Plain text only", "no markdown, emoji or em-dashes")
                rules.children.append(Node(state: .ok, name: "Repeat guard",
                                           detail: guardNote.isEmpty ? "no repeats in recent replies" : "blocking this turn: " + guardNote))
                rules.children.append(Node(state: .ok, name: "Momentum", detail: nudge ? "taking the initiative this turn" : "reacting, then moving the scene forward"))
                nodes.append(rules)
            } else if preset.systemPrompt == StylePreset.melodyPrompt {
                // Melody1437's own structured roleplay prompt.
                nodes.append(part("Melody prompt", "<character>", "character, world, memory and style"))
                nodes.append(part("World", "<world>"))
                nodes.append(part("Memory", "<memory>"))
                var style = part("Style", "<style>", "Chai length, she/you, opening voice")
                style.children.append(Node(state: .ok, name: "Repeat guard",
                                           detail: guardNote.isEmpty ? "no repeats in recent replies" : "blocking this turn: " + guardNote))
                style.children.append(Node(state: .ok, name: "Momentum", detail: nudge ? "taking the initiative this turn" : "reacting, then moving the scene forward"))
                style.children.append(Node(state: .ok, name: "hehe cooldown", detail: rest.isEmpty ? "ready" : "resting (used recently)"))
                nodes.append(style)
            } else {
                nodes.append(part("Character & world", "[CHARACTER & WORLD]", "card, setting and memory filled in"))
                nodes.append(part("Format & pacing", "[FORMAT & PACING]", "two half-paragraphs"))
                var director = part("Director instincts", "[DIRECTOR INSTINCTS]")
                director.children.append(Node(state: .ok, name: "Repeat guard",
                                              detail: guardNote.isEmpty ? "no repeats in recent replies" : "blocking this turn: " + guardNote))
                director.children.append(Node(state: .ok, name: "Momentum", detail: nudge ? "taking the initiative this turn" : "reacting, then moving the scene forward"))
                nodes.append(director)
                var symbols = part("Expressive symbols", "[EXPRESSIVE SYMBOLS")
                symbols.children.append(Node(state: .ok, name: "hehe cooldown", detail: rest.isEmpty ? "ready" : "resting (used recently)"))
                nodes.append(symbols)
                nodes.append(part("Mood cues", "[MOOD CUES]"))
            }
            let firstReply = builder.messages(history: history).dropFirst().first
            let openingFirst = !builder.opening.isEmpty && firstReply?.role == "assistant"
                && firstReply?.content.hasPrefix(builder.macros(builder.opening).trimmingCharacters(in: .whitespacesAndNewlines)) == true
            nodes.append(Node(state: openingFirst ? .ok : .fail, name: "Opening message", detail: openingFirst ? "always kept first" : "not first in the chat"))
            var inner = part("Inner state", "[Inner State")
            inner.children = tracked("[Inner State | Mood: " + builder.mood)
            nodes.append(inner)
            var sceneTime = part("Scene & time", "[Scene & Time")
            sceneTime.children.append(Node(state: .ok, name: "Clock", detail: PromptBuilder.timeNote(history).replacingOccurrences(of: "Real time: ", with: "")))
            nodes.append(sceneTime)
            nodes.append(part("This turn", "[This Turn"))
        } else {
            // The phone's own models: the shared blocks.
            nodes.append(Node(state: wired("BODY ENGINE") ? .ok : .fail, name: "Body engine", detail: "short version for phone models"))
            nodes.append(Node(state: wired("CAST") ? .ok : .fail, name: "Cast",
                              detail: "\(card.name): \(builder.charPronouns.isEmpty ? "pronouns unclear from card" : builder.charPronouns) · you: \"you\""))
            nodes.append(Node(state: wired("CHARACTER:") ? .ok : .fail, name: "Character", detail: card.name))
            var mood = Node(state: has("MOOD ENGINE: ") || builder.mood.isEmpty ? .ok : .fail, name: "Mood")
            mood.children = tracked("MOOD ENGINE: ")
            mood.children.append(Node(state: .ok, name: "hehe cooldown", detail: rest.isEmpty ? "ready" : "resting (used recently)"))
            nodes.append(mood)
            nodes.append(Node(state: has("Real time:") ? .ok : .fail, name: "Time", detail: PromptBuilder.timeNote(history).replacingOccurrences(of: "Real time: ", with: "")))
            nodes.append(Node(state: .ok, name: "Repeat guard", detail: guardNote.isEmpty ? "no repeats in recent replies" : "blocking this turn: " + guardNote))
            nodes.append(Node(state: wired("THIS TURN") ? .ok : .fail, name: "This-turn notes", detail: "style line, time, nudges"))
        }

        nodes.append(Node(state: wired(settings.nsfw ? "NSFW ENGINE" : "NSFW: OFF") ? .ok : .fail, name: "NSFW engine",
                          detail: settings.nsfw ? "on" : (settings.isAdult ? "off" : "off (needs an 18+ birthday)")))

        // Memory engine: vectors work right now, summary and facts on file.
        var memory = Node(state: .ok, name: "Memory engine")
        if !memoryOn {
            memory.state = .off
            memory.detail = "Long-term memory is off in Settings"
        } else {
            let start = Date()
            do {
                let v = try await Embeddings.embed(["engine check"], store: store).first ?? []
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                let fine = v.count == 384 && abs(Memory.dot(v, v) - 1) < 0.01
                memory.children.append(Node(state: fine ? .ok : .fail, name: "Recall vectors",
                                            detail: fine ? "384-dim in \(ms) ms \(onPC ? "on your PC" : "on this phone")" : "bad vector (\(v.count) dims)"))
            } catch {
                memory.children.append(Node(state: .warn, name: "Recall vectors",
                                            detail: onPC ? "PC memory model not answering (update System Helper?)" : "memory model still downloading"))
            }
            let indexed = chat.messages.filter { mem.vector(for: $0) != nil }.count
            memory.children.append(Node(state: .ok, name: "Indexed messages", detail: "\(indexed) of \(chat.messages.count)"))
            memory.children.append(Node(state: mem.summary.isEmpty ? .warn : .ok, name: "Story summary",
                                        detail: mem.summary.isEmpty ? "starts after 15 messages" : "\(mem.summarizedCount) messages summarized"))
            let factCount = mem.facts.user.count + mem.facts.relationship.count + mem.facts.plot.count
            memory.children.append(Node(state: .ok, name: "Saved facts", detail: "\(factCount)"))
        }
        nodes.append(memory)

        // Scene engine + the PC notes model that runs the trackers.
        var scene = Node(state: .ok, name: "Scene engine")
        if !onPC || !memoryOn {
            scene.state = .off
            scene.detail = !memoryOn ? "turn on Long-term memory" : "needs Computer mode"
        } else {
            scene.detail = builder.scene.isEmpty ? "no scene yet (updates after each reply)" : builder.scene
            if builder.scene.isEmpty { scene.state = .warn }
            let start = Date()
            let probe = [PromptMessage(role: "system", content: "Answer with one JSON object and nothing else."),
                         PromptMessage(role: "user", content: #"Reply {"ok": true}"#)]
            do {
                let answer = try await ComputerControl.memoryChat(probe, link: settings.computer, light: true)
                let ms = Int(Date().timeIntervalSince(start) * 1000)
                scene.children.append(Node(state: answer.contains("ok") ? .ok : .warn, name: "Notes model (Qwen 3.5 4B)",
                                           detail: "answered in \(ms) ms"))
            } catch {
                scene.children.append(Node(state: .warn, name: "Notes model (Qwen 3.5 4B)",
                                           detail: "not running yet: it starts (and downloads, the first time) on the next memory update"))
            }
        }
        nodes.append(scene)

        return render(title: "ENGINE CHECK · \(card.name)", nodes: nodes)
    }

    static func render(title: String, nodes: [Node]) -> String {
        var lines = [title, ""]
        func walk(_ list: [Node], _ indent: String) {
            for (i, n) in list.enumerated() {
                let last = i == list.count - 1
                lines.append(indent + (last ? "└─ " : "├─ ") + n.state.rawValue + " " + n.name + (n.detail.isEmpty ? "" : ": " + n.detail))
                walk(n.children, indent + (last ? "   " : "│  "))
            }
        }
        walk(nodes, "")
        var all: [Node] = []
        func flat(_ l: [Node]) { for n in l { all.append(n); flat(n.children) } }
        flat(nodes)
        let count = { (s: State) in all.filter { $0.state == s }.count }
        lines.append("")
        lines.append("\(count(.ok)) working · \(count(.warn)) waiting · \(count(.fail)) broken · \(count(.off)) off")
        return lines.joined(separator: "\n")
    }
}
