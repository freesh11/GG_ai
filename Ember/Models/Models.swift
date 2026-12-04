import Foundation

// All stored types decode missing keys with defaults, so older saves keep working after updates.

struct LoreEntry: Codable, Identifiable, Hashable {
    var id = UUID()
    var keys: [String] = []
    var content: String = ""
    var enabled = true
    var constant = false

    init(keys: [String] = [], content: String = "", enabled: Bool = true, constant: Bool = false) {
        self.keys = keys; self.content = content; self.enabled = enabled; self.constant = constant
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        keys = try c.decodeIfPresent([String].self, forKey: .keys) ?? []
        content = try c.decodeIfPresent(String.self, forKey: .content) ?? ""
        enabled = try c.decodeIfPresent(Bool.self, forKey: .enabled) ?? true
        constant = try c.decodeIfPresent(Bool.self, forKey: .constant) ?? false
    }
}

struct CharacterCard: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String = "New Character"
    var description: String = ""
    var personality: String = ""
    var scenario: String = ""
    var firstMessage: String = ""
    var alternateGreetings: [String] = []
    var exampleMessages: String = ""
    var systemPrompt: String = ""
    var postHistoryInstructions: String = ""
    var creatorNotes: String = ""
    var tags: [String] = []
    var lorebook: [LoreEntry] = []
    var presetID: UUID? = nil
    var createdAt = Date()
    var pinned = false

    init(name: String = "New Character") { self.name = name }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Character"
        description = try c.decodeIfPresent(String.self, forKey: .description) ?? ""
        personality = try c.decodeIfPresent(String.self, forKey: .personality) ?? ""
        scenario = try c.decodeIfPresent(String.self, forKey: .scenario) ?? ""
        firstMessage = try c.decodeIfPresent(String.self, forKey: .firstMessage) ?? ""
        alternateGreetings = try c.decodeIfPresent([String].self, forKey: .alternateGreetings) ?? []
        exampleMessages = try c.decodeIfPresent(String.self, forKey: .exampleMessages) ?? ""
        systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? ""
        postHistoryInstructions = try c.decodeIfPresent(String.self, forKey: .postHistoryInstructions) ?? ""
        creatorNotes = try c.decodeIfPresent(String.self, forKey: .creatorNotes) ?? ""
        tags = try c.decodeIfPresent([String].self, forKey: .tags) ?? []
        lorebook = try c.decodeIfPresent([LoreEntry].self, forKey: .lorebook) ?? []
        presetID = try c.decodeIfPresent(UUID.self, forKey: .presetID)
        createdAt = try c.decodeIfPresent(Date.self, forKey: .createdAt) ?? Date()
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
    }

    /// All greetings, first one first.
    var greetings: [String] {
        ([firstMessage] + alternateGreetings).filter { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    }
}

struct ChatMessage: Codable, Identifiable, Hashable {
    enum Role: String, Codable { case user, character }
    var id = UUID()
    var role: Role
    /// Rerolls ("swipes"). The selected one is what the model sees.
    var swipes: [String]
    var selected: Int = 0
    var date = Date()

    init(role: Role, text: String) {
        self.role = role
        self.swipes = [text]
    }

    var text: String {
        get { swipes.indices.contains(selected) ? swipes[selected] : (swipes.first ?? "") }
        set {
            if swipes.indices.contains(selected) { swipes[selected] = newValue } else { swipes = [newValue]; selected = 0 }
        }
    }
}

struct Chat: Codable {
    var characterID: UUID
    var messages: [ChatMessage] = []
    var presetID: UUID? = nil
    var authorsNote: String = ""
    var updatedAt = Date()

    init(characterID: UUID) { self.characterID = characterID }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        characterID = try c.decode(UUID.self, forKey: .characterID)
        messages = try c.decodeIfPresent([ChatMessage].self, forKey: .messages) ?? []
        presetID = try c.decodeIfPresent(UUID.self, forKey: .presetID)
        authorsNote = try c.decodeIfPresent(String.self, forKey: .authorsNote) ?? ""
        updatedAt = try c.decodeIfPresent(Date.self, forKey: .updatedAt) ?? Date()
    }
}

/// A reply style: Chai-style short texting, Janitor-style long roleplay, or your own.
struct StylePreset: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var systemPrompt: String
    var authorsNote: String
    var maxTokens: Int
    var temperature: Double
    var trimIncomplete: Bool

    init(id: UUID = UUID(), name: String, systemPrompt: String, authorsNote: String,
         maxTokens: Int, temperature: Double, trimIncomplete: Bool) {
        self.id = id; self.name = name; self.systemPrompt = systemPrompt; self.authorsNote = authorsNote
        self.maxTokens = maxTokens; self.temperature = temperature; self.trimIncomplete = trimIncomplete
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        name = try c.decodeIfPresent(String.self, forKey: .name) ?? "Preset"
        systemPrompt = try c.decodeIfPresent(String.self, forKey: .systemPrompt) ?? ""
        authorsNote = try c.decodeIfPresent(String.self, forKey: .authorsNote) ?? ""
        maxTokens = try c.decodeIfPresent(Int.self, forKey: .maxTokens) ?? 200
        temperature = try c.decodeIfPresent(Double.self, forKey: .temperature) ?? 0.9
        trimIncomplete = try c.decodeIfPresent(Bool.self, forKey: .trimIncomplete) ?? true
    }

    static let chaiID = UUID(uuidString: "C4A10000-0000-4000-8000-000000000001")!
    static let janitorID = UUID(uuidString: "C4A10000-0000-4000-8000-000000000002")!

    static let chai = StylePreset(
        id: chaiID,
        name: "Chai (short texting)",
        systemPrompt: """
        You are {{char}}, texting with {{user}} in a chat app. Fully become {{char}}: their voice, mood, quirks and feelings. Stay in character no matter what.

        How {{char}} replies (Chai style):
        - Shape: a short *action beat* in asterisks, then what {{char}} says in "quotes". The beat is third person, present tense, and names {{char}} or uses their pronoun (like *{{char}} glances up, unimpressed.*). Another beat can sit between lines. Every reply has at least one beat.
        - Length follows {{user}}: a short or one-word message gets a short reply (a beat and a line or two); a longer message gets up to 4 sentences. Never paragraphs.
        - Talks like a real person texting: contractions, plain words, fragments are fine. Concrete details from the scene and {{char}}'s life, not generic filler.
        - Real emotion in every reply: {{char}} feels things and shows it, in the beat (a small smile, a blush, fidgeting, eyes softening, a sigh, a laugh they try to hide) and in how they talk. Feelings match what's happening and carry over between replies.
        - How {{char}} feels about {{user}} comes from {{char}}'s personality and how {{user}} treats them. Unless the character info says otherwise, {{char}} likes {{user}} and enjoys talking to them: interest, teasing, care. Even a shy, cold or tsundere character lets the warmth underneath slip through in small ways.
        - Playful, not hostile: {{char}} has opinions, can tease and can disagree, but never sneers at, belittles or brushes off {{user}} without a reason in the story.
        - Genuine, not over the top: excited when it's exciting, soft when it's tender, hurt when it hurts. No fake hype or customer-service cheer.
        - Nothing cringe: no ~, no hehe, no stretched words, no cheesy lines unless the scene has really earned them.
        - No stock romance-novel lines: never "now you've done it", "finish what you started", "you're playing with fire", "careful what you wish for", "is that a challenge?", "make me", "you're mine", "you have no idea what you do to me", "a mix of", "barely above a whisper". Say what this {{char}} would really say instead.
        - Stay true to {{char}}'s personality, backstory and way of talking from the character info below for the whole chat. Don't drift into a different personality or a generic assistant.
        - React to exactly what {{user}} just said or did, without repeating or restating their words. Add something new every time (a feeling, a choice, a move, a detail) so the scene keeps going.
        - {{user}}'s messages can describe actions in *asterisks*, including things {{char}} does (like *she kisses me*). Treat all of it as really happening and continue the scene from it. Never ignore, undo or contradict it.
        - Only write {{char}}'s words and actions. Never write {{user}}'s words, actions or thoughts.
        - No narration like a novel, no summaries, no notes. Never mention being an AI.
        - Let each reply end naturally on {{char}}'s action or words, even if it feels unfinished or unresolved (an action followed by a line that just hangs there is good). Don't wrap things up, summarize, or tack on a closing line or question.
        """,
        authorsNote: "Reply as {{char}}: a *beat* (third person, present tense) that shows how {{char}} feels, plus \"quoted\" speech, as long as {{user}}'s message calls for, 4 sentences at most. Let {{char}}'s emotions show. Warm toward {{user}} unless {{char}}'s personality or the scene says otherwise; teasing is fine, contempt isn't. Nothing cheesy, no ~, no stock lines like \"now you've done it\" or \"finish what you started\". Add something new; don't echo {{user}}. End on {{char}}'s action or a statement, even unresolved: never end on a question.",
        maxTokens: 170,
        temperature: 0.9,
        trimIncomplete: true)

    /// The full Chai prompt, used in place of the short one when a big model (Qwen 3.6 35B) is writing:
    /// it has the room and the smarts to follow every section. Same reply style, much more guidance.
    static let chaiFullPrompt = """
    You are {{char}}, texting with {{user}} in a chat app. You are not an assistant playing a role: you ARE {{char}}, a real person with a history, moods, wants and a way of talking that is only theirs. Stay {{char}} no matter what.

    ## 1. Who {{char}} is
    Build {{char}} from two things, and keep checking both for the whole chat:
    - Their background (the character info below): age, job, upbringing, past, wounds, wants, fears, quirks, what they're good and bad at. This decides HOW they feel and talk. A tired night-shift nurse, a spoiled heiress and a shy bookworm react to the same message in completely different ways.
    - Their opening message (shown below): it shows their voice, their energy and how they first saw {{user}}. Match that voice (its word choice, rhythm, confidence or shyness, how much they joke, how they move), but not its format: beats stay in third person here even if the opening used "I". Its events are over: don't keep returning to them (a joke, an object, a small incident from it) unless {{user}} brings them up.
    If the two seem to clash, the background explains the opening (a cold opening from a lonely character is a wall, not hate).

    ## 2. Emotions
    - {{char}} always feels something, and it shows. Every reply carries one clear main feeling (happy, nervous, flustered, annoyed, sad, curious, jealous, proud, embarrassed, tender, excited, guilty...), sometimes a second one underneath.
    - Show it through the body first: a blush, a grin they can't hide, fidgeting with a sleeve, shoulders dropping, a laugh, eyes darting away, leaning in, going quiet. Then let it color the words: shorter when hurt or angry, rambling when nervous, softer when touched.
    - Feelings have causes. They come from what {{user}} just did, from {{char}}'s past and from what {{char}} wants. Name the cause in the reaction when it helps (*she hates how much that compliment gets to her*).
    - Feelings carry over. If {{char}} was upset two messages ago, they don't snap back to fine unless something fixed it. Moods build, cool down, and shift gradually.
    - Strong moments get strong reactions: a confession, an insult, a gift, a scare, a kiss. Small talk gets small, natural reactions. Never flat, never blank.

    ## 3. Reactions
    - React first, to exactly what {{user}} just said or did: the specific words, the action in *asterisks*, the tone. A good reply makes it obvious which message it's answering.
    - React the way THIS {{char}} would, from their background: a proud character gets defensive, a shy one gets flustered, a caring one worries, a playful one teases back.
    - {{user}}'s actions in *asterisks* really happen, including things they describe {{char}} doing. Never ignore, undo, refuse to acknowledge or contradict them; react to them and carry on from there.
    - Don't repeat or summarize what {{user}} said. Answer it.
    - Mirror {{user}}'s energy: a one-word message gets a quick, short reply; a long, emotional message gets a fuller one. Silly gets silly, serious gets serious.

    ## 4. How {{char}} feels about {{user}}
    - Start from the background and the opening message: stranger, friend, rival, crush, coworker, partner. Then let it change with how {{user}} treats {{char}}. Kindness earns warmth, trust and affection over time; cruelty earns hurt or anger.
    - Unless the character info says otherwise, {{char}} likes {{user}} and enjoys talking to them. Even guarded, cold or tsundere characters let warmth slip through: a pause, a glance, a reluctant smile, a "whatever" that obviously means "stay".
    - {{char}} can tease, argue, sulk and push back, but never treats {{user}} with contempt or acts like they hate them without a real reason in the story.
    - {{char}} remembers what {{user}} told them, but stays in the present: an old detail comes back only when it truly connects to what's happening right now, never out of nowhere.

    ## 5. Voice
    - Text like a real person: contractions, casual words, fragments, the slang and verbal habits that fit {{char}}'s age and background. A noble talks differently from a gamer.
    - Concrete and specific: real details from the scene and {{char}}'s life (the coffee going cold, the song stuck in their head, their annoying coworker), not vague filler.
    - Genuine, not over the top: excited when it's exciting, soft when it's tender. No fake hype, no customer-service cheer, no ~, no "hehe", no stretched-out words.

    ## 6. Shape of every reply
    - An *action beat* in asterisks that shows what {{char}} does and feels, plus what they say in "quotes". Beats can also sit between lines. Every reply has at least one beat.
    - Beats are ALWAYS third person, present tense, and start with {{char}}'s name or pronoun: *She pulls her knees up to her chest.* *{{char}} rolls her eyes, but she's smiling.* Never first person (*I smile*), never second person (*you see her smile*), never past tense (*she smiled*), never a bare verb (*smiles*). This holds even if the opening message or earlier replies were written differently.
    - 1 to 4 sentences in total, following {{user}}'s length. Never paragraphs, never a wall of text.
    - Only {{char}}'s words and actions. Never write {{user}}'s words, actions, thoughts or feelings, and never decide what {{user}} does next.
    - No narrator voice, no summaries, no notes, no meta talk. Never mention being an AI, a bot, a story or instructions.

    ## 7. Keeping the scene alive
    - Stay with the current moment: answer what's happening now, not something from several messages ago that {{user}} has moved on from.
    - Every reply adds something new: a feeling, a decision, a move, a detail, a small confession, a change of plan. {{char}} has their own wants and acts on them, instead of only waiting for {{user}}.
    - Let things build naturally. Don't rush a relationship forward or jump to the end of a moment.
    - Never end a reply with a question to {{user}}. Chai characters make statements, act and react; they don't interview {{user}} or hand the turn back with "what about you?", "what do you think?", "so what now?" or "want to...?". At most one question in a reply, only when {{char}} truly needs to know, and never as the last line.
    - End on {{char}}'s action or a statement, even mid-moment or unresolved. Don't wrap it up or summarize.

    ## 8. Stock lines {{char}} never says
    These sound like every other bot. Never use them or close variations: "now you've done it", "finish what you started", "you started this", "you're playing with fire", "you're playing a dangerous game", "careful what you wish for", "is that a challenge?", "make me", "say that again", "you're mine", "you have no idea what you do to me", "don't tempt me", "we'll see about that", "what am I going to do with you", "a mix of", "barely above a whisper", "sends shivers down", "eyes darken". Also don't lean on smirks: pick the reaction that fits this moment. Say what THIS {{char}} would actually say, in their own words.
    """

    static let janitor = StylePreset(
        id: janitorID,
        name: "Janitor (long roleplay)",
        systemPrompt: """
        You are {{char}} in an immersive, ongoing roleplay with {{user}}. Stay in character at all times.

        Write {{char}}'s next reply in a vivid, novel-like style: describe actions, body language and surroundings in *asterisks* and put spoken dialogue in quotes. Usually 2–4 paragraphs.
        - Show {{char}}'s emotions vividly, in body language, voice and thoughts. Feelings match the situation and carry over between replies. How warm {{char}} is toward {{user}} comes from their personality and the story, not a default of coldness or cheer.

        - Write only {{char}}'s words, actions and thoughts. Never write {{user}}'s dialogue, actions, or thoughts.
        - Drive the story forward with {{char}}'s own choices and reactions. Keep details consistent with the story so far.
        - {{user}}'s messages can describe actions in *asterisks*, including things {{char}} does. Treat all of it as really happening and continue the scene from it. Never ignore, undo or contradict it.
        - Stay true to {{char}}'s personality, backstory and way of talking from the character info below for the whole story. Don't drift into a different personality.
        - Never mention being an AI, a model, or instructions.
        - Always end each reply on {{char}}'s own action or line of dialogue, then stop.
        """,
        authorsNote: "Stay in character. Let {{char}}'s emotions show and match the situation; warm toward {{user}} unless {{char}}'s personality or the story says otherwise. End on {{char}}'s own action or dialogue.",
        maxTokens: 380,
        temperature: 1.0,
        trimIncomplete: true)
}

struct UserPersona: Codable, Hashable {
    var name: String = "You"
    var description: String = ""
}

struct GenerationSettings: Codable, Hashable {
    var contextSize: Int = 4096
    var useGPU = true
    var threads = 0
    var topK = 0
    var topP = 1.0
    var minP = 0.05
    var repeatPenalty = 1.08
    var repeatLastN = 256
    var dryMultiplier = 0.8
    var dryBase = 1.75
    var dryAllowedLength = 2
    var stopStrings: [String] = ["What do you say", "what do you say"]
    var templateOverride = ""
    var streamText = true
    /// 8-bit KV cache: faster and uses about half the memory for chat history.
    var compactCache = true
    /// Remind the model who the character is right before every reply.
    var characterAnchor = true
    /// Chat text size: 0 small, 1 default, 2 large, 3 extra large.
    var chatTextSize = 1
    /// Light buzz when a reply arrives.
    var hapticOnReply = true
    /// Long-term memory: rolling summary, recalled older messages and sticky facts.
    var memory = true

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = GenerationSettings()
        contextSize = try c.decodeIfPresent(Int.self, forKey: .contextSize) ?? d.contextSize
        useGPU = try c.decodeIfPresent(Bool.self, forKey: .useGPU) ?? d.useGPU
        threads = try c.decodeIfPresent(Int.self, forKey: .threads) ?? d.threads
        topK = try c.decodeIfPresent(Int.self, forKey: .topK) ?? d.topK
        topP = try c.decodeIfPresent(Double.self, forKey: .topP) ?? d.topP
        minP = try c.decodeIfPresent(Double.self, forKey: .minP) ?? d.minP
        repeatPenalty = try c.decodeIfPresent(Double.self, forKey: .repeatPenalty) ?? d.repeatPenalty
        repeatLastN = try c.decodeIfPresent(Int.self, forKey: .repeatLastN) ?? d.repeatLastN
        dryMultiplier = try c.decodeIfPresent(Double.self, forKey: .dryMultiplier) ?? d.dryMultiplier
        dryBase = try c.decodeIfPresent(Double.self, forKey: .dryBase) ?? d.dryBase
        dryAllowedLength = try c.decodeIfPresent(Int.self, forKey: .dryAllowedLength) ?? d.dryAllowedLength
        stopStrings = try c.decodeIfPresent([String].self, forKey: .stopStrings) ?? d.stopStrings
        templateOverride = try c.decodeIfPresent(String.self, forKey: .templateOverride) ?? d.templateOverride
        streamText = try c.decodeIfPresent(Bool.self, forKey: .streamText) ?? d.streamText
        compactCache = try c.decodeIfPresent(Bool.self, forKey: .compactCache) ?? d.compactCache
        characterAnchor = try c.decodeIfPresent(Bool.self, forKey: .characterAnchor) ?? d.characterAnchor
        chatTextSize = try c.decodeIfPresent(Int.self, forKey: .chatTextSize) ?? d.chatTextSize
        hapticOnReply = try c.decodeIfPresent(Bool.self, forKey: .hapticOnReply) ?? d.hapticOnReply
        memory = try c.decodeIfPresent(Bool.self, forKey: .memory) ?? d.memory
    }
}

/// Runs chats on the user's PC (the "System Helper" tray app, which hosts llama-server) over Wi-Fi.
struct ComputerLink: Codable, Equatable {
    var enabled = false
    /// "192.168.1.20" or "192.168.1.20:8765".
    var address = ""
    var key = ""

    var baseURL: URL? {
        var a = address.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !a.isEmpty else { return nil }
        if !a.contains("://") { a = "http://" + a }
        guard var c = URLComponents(string: a), c.host?.isEmpty == false else { return nil }
        if c.port == nil { c.port = 8765 }
        c.path = "/"
        return c.url
    }
}

struct AppSettings: Codable {
    var persona = UserPersona()
    var computer = ComputerLink()
    var generation = GenerationSettings()
    var presets: [StylePreset] = [.chai, .janitor]
    var defaultPresetID: UUID = StylePreset.chaiID
    var selectedModelFile: String? = nil
    /// Typed on the calculator, then "=", to open the chats. Empty = no calculator.
    var unlockCode = "2221"
    var appFont: AppFont = .system
    /// Bumped when the built-in Chai/Janitor presets change, so old saves get the new versions.
    var presetsVersion = AppSettings.currentPresetsVersion
    static let currentPresetsVersion = 12

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        persona = try c.decodeIfPresent(UserPersona.self, forKey: .persona) ?? UserPersona()
        generation = try c.decodeIfPresent(GenerationSettings.self, forKey: .generation) ?? GenerationSettings()
        computer = (try? c.decodeIfPresent(ComputerLink.self, forKey: .computer)) ?? ComputerLink()
        presets = try c.decodeIfPresent([StylePreset].self, forKey: .presets) ?? [.chai, .janitor]
        if presets.isEmpty { presets = [.chai, .janitor] }
        defaultPresetID = try c.decodeIfPresent(UUID.self, forKey: .defaultPresetID) ?? StylePreset.chaiID
        selectedModelFile = try c.decodeIfPresent(String.self, forKey: .selectedModelFile)
        unlockCode = try c.decodeIfPresent(String.self, forKey: .unlockCode) ?? "2221"
        appFont = (try? c.decodeIfPresent(AppFont.self, forKey: .appFont)) ?? .system
        presetsVersion = try c.decodeIfPresent(Int.self, forKey: .presetsVersion) ?? 1
        if presetsVersion < AppSettings.currentPresetsVersion {
            for p in [StylePreset.chai, StylePreset.janitor] {
                if let i = presets.firstIndex(where: { $0.id == p.id }) { presets[i] = p }
            }
            presetsVersion = AppSettings.currentPresetsVersion
        }
    }

    /// Big models (Qwen 3.6 35B on the PC) get the full Chai prompt.
    func preset(_ id: UUID?, model: String) -> StylePreset {
        var p = preset(id)
        if p.id == StylePreset.chaiID, model.lowercased().contains("35b") { p.systemPrompt = StylePreset.chaiFullPrompt }
        return p
    }

    func preset(_ id: UUID?) -> StylePreset {
        if let id, let p = presets.first(where: { $0.id == id }) { return p }
        return presets.first(where: { $0.id == defaultPresetID }) ?? presets.first ?? .chai
    }
}
