import Foundation

/// Keeps each chat's long-term memory: saves it, adds meaning vectors for new messages after every reply,
/// and every 15 messages updates the rolling summary and the sticky facts (on the PC's small notes model in
/// Computer mode, otherwise the chat model).
/// Runs in the background on whichever engine chats use (the PC in Computer mode) and steps aside the
/// moment you send a message.
@MainActor
final class MemoryKeeper {
    static let shared = MemoryKeeper()

    private var cache: [UUID: ChatMemory] = [:]
    private var running: [UUID: CancelToken] = [:]
    private let dir: URL = {
        let d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Memory/Chats", isDirectory: true)
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }()

    /// This chat's memory. A cleared or brand-new chat gets a fresh one.
    func memory(for chat: Chat) -> ChatMemory {
        var m = cache[chat.characterID] ?? load(chat.characterID)
        if let first = m.firstMessageID, first != chat.messages.first?.id { m = m.carriedOver() }
        m.summarizedCount = min(m.summarizedCount, chat.messages.count)
        cache[chat.characterID] = m
        return m
    }

    /// Applies a change to the newest copy, so the background pass and your own edits don't overwrite each other.
    private func change(_ id: UUID, _ body: (inout ChatMemory) -> Void) {
        var m = cache[id] ?? load(id)
        body(&m)
        save(m, id)
    }

    /// Your edits (memory screen, "Remember this", branches).
    func edit(_ chat: Chat, _ body: (inout ChatMemory) -> Void) {
        pause(chat.characterID)
        var m = memory(for: chat)
        m.firstMessageID = chat.messages.first?.id
        body(&m)
        save(m, chat.characterID)
    }

    /// Reads a chat's memory from disk in the background (long chats have a big file), ready for `memory(for:)`.
    func warm(_ id: UUID) async {
        guard cache[id] == nil else { return }
        let file = url(id)
        let m = await Task.detached(priority: .userInitiated) { MemoryKeeper.read(file) }.value
        if cache[id] == nil { cache[id] = m }
    }

    /// Stops the background pass so a new message isn't kept waiting.
    func pause(_ characterID: UUID) {
        running[characterID]?.cancel()
        running[characterID] = nil
    }

    func afterReply(card: CharacterCard, store: DataStore, models: ModelManager) {
        guard store.settings.generation.memory else { return }
        pause(card.id)
        let cancel = CancelToken()
        running[card.id] = cancel
        Task { await work(card: card, store: store, models: models, cancel: cancel) }
    }

    private func work(card: CharacterCard, store: DataStore, models: ModelManager, cancel: CancelToken) async {
        let chat = store.chat(for: card)
        var mem = memory(for: chat)
        mem.firstMessageID = chat.messages.first?.id
        change(card.id) { $0.firstMessageID = mem.firstMessageID }
        let skip = [card.name, store.settings.persona.name]

        // 0. Computer mode: the PC's notes model writes down where everyone is now, before you reply.
        if store.settings.computer.enabled, let last = chat.messages.last, last.role == .character,
           let t = await updateScene(chat, mem: mem, card: card, store: store), !cancel.isCancelled {
            mem.scene = t.scene
            mem.mood = t.mood ?? mem.mood
            mem.bond = t.bond ?? mem.bond
            if let o = t.others { mem.others = o.isEmpty ? nil : o }
            mem.sceneAfter = last.id
            let met = (t.others ?? "").split(separator: ";").map(String.init)
            change(card.id) {
                $0.scene = mem.scene; $0.mood = mem.mood; $0.bond = mem.bond; $0.others = mem.others; $0.sceneAfter = mem.sceneAfter
                if !met.isEmpty { $0.people = Memory.mergePeople($0.people ?? [], met, skip: skip) }
            }
        }

        // 1. Meaning vectors for messages that don't have a current one, newest first, a few dozen per pass
        //    (older chats fill in over the next replies).
        let missing = Array(chat.messages.reversed().filter { !$0.text.isEmpty && mem.vector(for: $0) == nil }.prefix(48))
        for start in stride(from: 0, to: missing.count, by: 16) {
            if cancel.isCancelled { break }
            let batch = Array(missing[start..<min(start + 16, missing.count)])
            guard let vectors = try? await Embeddings.embed(batch.map(\.text), store: store),
                  vectors.count == batch.count else { break }
            for (m, v) in zip(batch, vectors) {
                mem.vectors[m.id.uuidString] = .init(hash: Memory.hash(m.text), floats: v)
            }
        }
        let ids = Set(chat.messages.map { $0.id.uuidString })
        mem.vectors = mem.vectors.filter { ids.contains($0.key) }
        change(card.id) { $0.vectors = mem.vectors }
        mem = memory(for: chat)

        // 2. Every 15 new messages: fold them into the summary and facts.
        guard !cancel.isCancelled, chat.messages.count - mem.summarizedCount >= 15,
              let update = await summarize(chat, mem: mem, card: card, store: store, models: models, cancel: cancel),
              !cancel.isCancelled else { return }
        change(card.id) {
            // Edited or branched while it was being written: drop this one, the next reply redoes it.
            guard $0.summary == mem.summary, $0.facts == mem.facts, $0.summarizedCount == mem.summarizedCount else { return }
            $0.summary = update.summary
            $0.facts = update.facts
            $0.summarizedCount += update.count
            $0.addMoments(update.moments)
            $0.people = Memory.mergePeople($0.people ?? [], update.people, skip: skip)
        }
        if running[card.id] === cancel { running[card.id] = nil }
    }

    private func updateScene(_ chat: Chat, mem: ChatMemory, card: CharacterCard,
                             store: DataStore) async -> (scene: String, mood: String?, bond: String?, others: String?)? {
        let user = store.settings.persona.name, char = card.name
        let recent = chat.messages.suffix(6).map {
            "\($0.role == .user ? user : char): \($0.text.count > 1200 ? String($0.text.suffix(1200)) : $0.text)"
        }.joined(separator: "\n\n")
        let system = """
        You track an ongoing roleplay between \(char) and \(user). Answer with one JSON object and nothing else:
        {"scene": "...", "mood": "...", "relationship": "...", "others": "..."}
        - scene: 1 to 3 short present-tense sentences about right now: where they are and what it's like there (time of day, weather or light, other people around, if known); each person's position and posture and what they're on (bed, couch, floor, chair...); how they're positioned relative to each other and any physical contact (whose hands are where); clothing that has changed; anything in their hands. Only physical facts the messages establish. In \(user)'s messages, "I" and "my" mean \(user), and a "she" or "he" acting on \(user) means \(char) (or another person named), never \(user) doing it to themselves.
        - mood: how \(char) feels right now, in words, including mixed feelings and how strong each is, and which way it's heading (e.g. "mostly annoyed, a little hurt underneath, starting to soften"). No numbers or percentages.
        - relationship: how \(char) feels about \(user) overall, exactly in this shape: "Trust: ..., Affection: ..., Attraction: ..., Tension: ..., Status: ..." with a few words each, including which way it's moving (e.g. "Trust: growing, more than she admits, Affection: clearly fond, Attraction: there but hidden, Tension: low, Status: friends"). Changes slowly, and attraction grows slowly from first meeting. Status is one of: strangers, acquaintances, friends, flirting, dating, partners. Only move it to dating or partners when the messages clearly make them a couple (they agree to date, a confession is accepted, they call each other partners); otherwise keep the previous status. No numbers.
        - others: everyone else present in the scene right now besides \(char) and \(user) (people \(user) brought in count), separated by "; ", each as "Name (who they are): how they feel right now and what they want or are about to do, heard: a few words, didn't hear: a few words" (commas inside one person, never semicolons) (e.g. "Mark (\(user)'s editor): frazzled and impatient, wants the article before Christmas, about to nag again"). Use their own personality from how they've acted. Write "none" if nobody else is there or everyone has left.
        Keep anything from the previous state the latest messages didn't change.
        """
        let about = String((card.personality.isEmpty ? card.description : card.personality).prefix(600))
        let input = """
        About \(char): \(about)

        Previous state:
        scene: \(mem.scene ?? "(none yet)")
        mood: \(mem.mood ?? "(none yet)")
        relationship: \(mem.bond ?? "(none yet)")
        others: \(mem.others ?? "none")

        Latest messages:
        \(recent)
        """
        let prompt = [PromptMessage(role: "system", content: system), PromptMessage(role: "user", content: input)]
        guard let text = try? await ComputerControl.memoryChat(prompt, link: store.settings.computer, light: true) else { return nil }
        return Memory.parseTracker(text)
    }

    private struct Update {
        var summary: String, facts: MemoryFacts, count: Int, moments: [String], people: [String]
    }

    private func parse(_ text: String, count: Int) -> Update? {
        guard let u = Memory.parseUpdate(text) else { return nil }
        let extra = Memory.parseExtras(text)
        return Update(summary: u.summary, facts: u.facts, count: count, moments: extra.moments, people: extra.people)
    }

    private func summarize(_ chat: Chat, mem: ChatMemory, card: CharacterCard, store: DataStore, models: ModelManager,
                           cancel: CancelToken) async -> Update? {
        let settings = store.settings
        let user = settings.persona.name, char = card.name

        // Up to 30 new messages, as many as fit comfortably in the context (about 3 characters a token).
        let room = min(18_000, max(2_000, (settings.generation.contextSize - 1_400) * 3)) // also fits the PC's 8K notes model
        var chunk: [ChatMessage] = []
        var used = 0
        for m in chat.messages[mem.summarizedCount...].prefix(30) {
            let line = "\(m.role == .user ? user : char): \(m.text)"
            if !chunk.isEmpty && used + line.count > room { break }
            chunk.append(m)
            used += line.count + 2
        }
        let transcript = chunk.map { "\($0.role == .user ? user : char): \($0.text)" }.joined(separator: "\n\n")
        let currentFacts = (try? JSONEncoder().encode(mem.facts)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"

        let system = """
        You keep the long-term memory of an ongoing roleplay between \(user) and \(char). Read the summary so far, \
        the current facts and the new messages, then answer with one JSON object and nothing else:
        {"summary": "the whole story so far in 6-10 sentences, past tense: key events, places, names, promises", \
        "user": ["lasting facts about \(user): name, looks, likes, past"], \
        "relationship": ["how \(char) feels about \(user) and where they stand now: warmth, trust, tension, affection"], \
        "plot": ["open story threads, plans and promises still to happen"], \
        "moments": ["at most 2 turning points in the new messages worth remembering for good, or none"], \
        "people": ["each side character besides \(char) and \(user), as \"Name (who they are): how they feel now, heard: ..., didn't hear: ...\""]}
        Keep facts that are still true, update ones that changed, drop ones that no longer apply. \
        Each fact is one short sentence; at most 8 per list.
        """
        let input = """
        Summary so far:
        \(mem.summary.isEmpty ? "(none yet)" : mem.summary)

        Current facts:
        \(currentFacts)

        New messages:
        \(transcript)
        """
        let prompt = [PromptMessage(role: "system", content: system), PromptMessage(role: "user", content: input)]
        // Computer mode: only the PC's notes model. Never the chat model from here: it has one slot, so a memory
        // pass there makes your next reply wait and re-read the whole chat. Not ready yet → tried after the next reply.
        if settings.computer.enabled {
            guard let text = try? await ComputerControl.memoryChat(prompt, link: settings.computer),
                  !cancel.isCancelled else { return nil }
            return parse(text, count: chunk.count)
        }
        guard !cancel.isCancelled,
              let engine = try? await ChatController.activeEngine(store: store, models: models) else { return nil }
        var params = GenParams()
        params.maxTokens = 1000
        params.temperature = 0.1
        params.stopStrings = ["<|im_end|>", "<|eot_id|>", "</s>", "<end_of_turn>"]
        guard let result = try? await engine.generate(
                messages: prompt,
                templateOverride: settings.generation.templateOverride, prefill: "{", params: params,
                cancel: cancel, update: { _ in }),
              result.reason != .cancelled, result.reason != .interrupted
        else { return nil }
        return parse("{" + result.text, count: chunk.count)
    }

    // MARK: Files

    private func url(_ id: UUID) -> URL { dir.appendingPathComponent(id.uuidString + ".json") }

    private func load(_ id: UUID) -> ChatMemory { MemoryKeeper.read(url(id)) }

    nonisolated private static func read(_ file: URL) -> ChatMemory {
        guard let data = try? Data(contentsOf: file),
              let m = try? JSONDecoder().decode(ChatMemory.self, from: data) else { return ChatMemory() }
        return m
    }

    /// One at a time, so an older save can't land on top of a newer one.
    private let saveQueue = DispatchQueue(label: "ember.memory-save", qos: .utility)

    private func save(_ m: ChatMemory, _ id: UUID) {
        cache[id] = m
        let target = url(id)
        saveQueue.async { if let data = try? JSONEncoder().encode(m) { try? data.write(to: target, options: .atomic) } }
    }
}
