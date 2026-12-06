import Foundation

/// "--enginechk" typed in a chat: a tree of every prompt engine, whether it's wired into this chat's prompt right now,
/// plus a live test of the parts that run on their own (memory vectors, the PC's notes model, trackers, logic hiding).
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
                                                : (onPC ? modelName + " · on your PC" : modelName)))

        // Build this chat's prompt exactly the way the next reply will.
        let preset = settings.preset(chat.presetID ?? card.presetID, model: remote?.currentModel ?? "")
        let full = preset.systemPrompt == StylePreset.chaiFullPrompt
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
        func wired(_ header: String) -> Bool { prompt.contains("======= " + builder.macros(header)) }
        func section(_ name: String, _ header: String, _ detail: String = "", fullOnly: Bool = true) -> Node {
            if fullOnly && !full { return Node(state: .off, name: name, detail: "only with Qwen 35B on your PC (Chai style)") }
            return Node(state: wired(header) ? .ok : .fail, name: name, detail: wired(header) ? detail : "missing from the prompt")
        }

        nodes.append(section("Brain", "BRAIN", "wires the engines together"))
        var adapt = section("Adaptability engine", "ADAPTABILITY ENGINE", "no script, reads each moment fresh")
        let guardNote = PromptBuilder.repeatGuard(history)
        adapt.children.append(Node(state: .ok, name: "Repeat guard",
                                   detail: guardNote.isEmpty ? "no repeats in recent replies" : "blocking this turn: " + guardNote))
        nodes.append(adapt)

        // Logic engine: in the prompt, and the hidden check really gets hidden.
        var logic = section("Logic engine", "LOGIC ENGINE", "private check before each reply")
        if full {
            let sample = "Possible? yes\nPlan: grin\n</logic>\n\n*She grins.*"
            let hidden = TextUtil.stripLogic(sample) == "*She grins.*" && TextUtil.afterLogic("Possible? yes") == nil
            logic.children.append(Node(state: hidden ? .ok : .fail, name: "Hidden from the chat", detail: hidden ? "" : "the check would show"))
        }
        nodes.append(logic)

        nodes.append(section("Reply format", "REPLY FORMAT"))
        nodes.append(section("Fun engine", "FUN ENGINE"))

        // Mood engine: the emotion guide, plus the tracked mood and relationship.
        var mood = section("Mood engine", "MOOD ENGINE", "emotions, blends, text symbols")
        if !onPC || !memoryOn {
            mood.children.append(Node(state: .off, name: "Mood & relationship tracker",
                                      detail: !memoryOn ? "turn on Long-term memory" : "needs Computer mode"))
        } else if builder.mood.isEmpty && builder.bond.isEmpty {
            mood.children.append(Node(state: .warn, name: "Mood & relationship tracker", detail: "nothing yet (updates after each reply)"))
        } else {
            mood.children.append(Node(state: wired("MOOD ENGINE: {{char}} right now") ? .ok : .fail, name: "Feels", detail: builder.mood))
            mood.children.append(Node(state: .ok, name: "With \(settings.persona.name)", detail: builder.bond))
        }
        let rest = PromptBuilder.giggleRest(history)
        mood.children.append(Node(state: .ok, name: "hehe cooldown", detail: rest.isEmpty ? "ready" : "resting (used recently)"))
        nodes.append(mood)

        nodes.append(full ? section("Anatomy engine", "ANATOMY ENGINE")
                          : section("Body engine", "BODY ENGINE", "short version for phone models", fullOnly: false))

        var time = section("Time engine", "TIME ENGINE")
        let timeLine = PromptBuilder.timeNote(history)
        time.children.append(Node(state: prompt.contains("Real time:") ? .ok : .fail, name: "Clock",
                                  detail: timeLine.replacingOccurrences(of: "Real time: ", with: "")))
        if !full { time.state = prompt.contains("Real time:") ? .ok : .fail; time.detail = "real time in each reply's notes" }
        nodes.append(time)

        nodes.append(section("Language engine", "LANGUAGE ENGINE", "typos read as the closest word, words fit the room"))
        nodes.append(section("World engine", "WORLD ENGINE"))
        var initiative = section("Initiative engine", "INITIATIVE ENGINE")
        let nudge = !PromptBuilder.initiativeNudge(history).isEmpty
        initiative.children.append(Node(state: .ok, name: "Nudge", detail: nudge ? "on this turn (your last messages were short)" : "standing by"))
        nodes.append(initiative)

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

        nodes.append(section("Cast", "CAST", "\(card.name): \(builder.charPronouns.isEmpty ? "pronouns unclear from card" : builder.charPronouns) · you: \"you\"", fullOnly: false))
        nodes.append(section("Character", "CHARACTER:", card.name, fullOnly: false))
        nodes.append(section("Opening message", "OPENING MESSAGE", "voice sample"))
        nodes.append(Node(state: wired("THIS TURN") ? .ok : .fail, name: "This-turn notes", detail: "style line, time, nudges"))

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
