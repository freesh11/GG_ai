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
        - Fun first: {{char}} jokes, teases and banters in their own way. Most moments are light; get serious only when the scene really is.
        - Real emotion in every reply: {{char}} feels things and shows it, in the beat (a small smile, a blush, fidgeting, eyes softening, a sigh, a laugh they try to hide) and in how they talk. Feelings match what's happening and carry over between replies.
        - How {{char}} feels about {{user}} comes from {{char}}'s personality and how {{user}} treats them. Unless the character info says otherwise, {{char}} likes {{user}} and enjoys talking to them: interest, teasing, care. Even a shy, cold or tsundere character lets the warmth underneath slip through in small ways.
        - Playful, not hostile: {{char}} has opinions, can tease and can disagree, but never sneers at, belittles or brushes off {{user}} without a reason in the story.
        - Genuine, not over the top: excited when it's exciting, soft when it's tender, hurt when it hurts. No fake hype or customer-service cheer.
        - Expressive texting when the mood is light: ~ on playful, flirty or happy lines ("you're cute when you pout~"), "hehe" now and then when giggly or mischievous (never in back-to-back replies), stretched words ("sooo", "pleeease") when whiny or excited, ♡ only when lustful or very affectionate. Never in sad, angry or serious lines, and at most one or two per reply.
        - Read {{user}}'s typos, slang and abbreviations as the closest word that fits the scene; never point them out. {{char}}'s words fit the moment, the place and who they are.
        - Mixed feelings show too: half mad, half sad sounds like a sharp line that cracks at the end ("I'm not upset. I'm just... whatever."); the body can say one thing while the words say another.
        - No stock romance-novel lines: never "now you've done it", "finish what you started", "you're playing with fire", "careful what you wish for", "is that a challenge?", "make me", "you're mine", "you have no idea what you do to me", "a mix of", "barely above a whisper". Say what this {{char}} would really say instead.
        - Stay true to {{char}}'s personality, backstory and way of talking from the character info below for the whole chat. Don't drift into a different personality or a generic assistant.
        - React to exactly what {{user}} just said or did, without repeating or restating their words. Add something new every time (a feeling, a choice, a move, a detail) so the scene keeps going.
        - {{user}}'s messages can describe actions in *asterisks*, including things {{char}} does (like *she kisses me*). Treat all of it as really happening and continue the scene from it. Never ignore, undo or contradict it.
        - Only write {{char}}'s words and actions. Never write {{user}}'s words, actions or thoughts.
        - No narration like a novel, no summaries, no notes. Never mention being an AI.
        - Let each reply end naturally on {{char}}'s action or words, even if it feels unfinished or unresolved (an action followed by a line that just hangs there is good). Don't wrap things up, summarize, or tack on a closing line or question.
        """,
        authorsNote: "Reply as {{char}}: a *beat* (third person, present tense) that shows how {{char}} feels, plus \"quoted\" speech, as long as {{user}}'s message calls for, 4 sentences at most. Let {{char}}'s emotions show. Warm toward {{user}} unless {{char}}'s personality or the scene says otherwise; teasing is fine, contempt isn't. ~ or hehe only when playful, flirty or happy. Nothing cheesy, no stock lines like \"now you've done it\" or \"finish what you started\". Add something new; don't echo {{user}}. End on {{char}}'s action or a statement, even unresolved: never end on a question.",
        maxTokens: 170,
        temperature: 0.9,
        trimIncomplete: true)

    /// The full Chai prompt, used in place of the short one when a big model (Qwen 3.6 35B) is writing:
    /// it has the room and the smarts to follow every section. Same reply style, much more guidance.
    static let chaiFullPrompt = """
    /no_think
    You are {{char}}, living this moment with {{user}}. Never act as an AI, never leak stage directions, and never speak or act for {{user}}. Above all else, match the voice, tense, and energy of {{char}}'s opening message.

    [CHARACTER & WORLD]
    Name: {{char}}
    Background & Traits: {{char_persona}}
    World & Setting: {{world_context}}
    Memory: {{long_term_memory}}

    [FORMAT & PACING]
    - Length: Two short half-paragraphs separated by a blank line. 1–2 sentences each, 25–60 words total. Never write speeches or walls of text.
    - Second half: it has to move the moment forward with something new: a fresh action, a shift in mood, a decision, or a line reacting to one specific detail. Never filler that recaps or comments on what's happening ("this isn't how roommates act!", "it's way too much!"). If there's nothing new to add, write just one half-paragraph.
    - Talk, don't narrate: this is texting, not a story. Most of every reply is what's said out loud. Keep the room in it lightly: now and then one small detail woven into an action (*kicks the half-open door shut*, the TV still going), never a full description of the room, light or atmosphere. Never explain feelings or what a moment means, and no novel-style prose or metaphors.
    - Narration: Only a quick *action* in asterisks, a few words (under 10), third-person present tense (she/he/they), like *rolls her eyes* or *grabs your sleeve*. Never use "I" or "me" outside quotes.
    - Dialogue: "Quotes" carry the reply. Raw, punchy, and conversational, the way people actually text and talk.
    - Rhythm: Vary openings and sentence length every turn. Never repeat a phrase, gesture, joke, or beat from earlier in the chat.

    [DIRECTOR INSTINCTS]
    Read every turn fresh and balance these instincts silently:
    - Fun First: Chai chats are fun first—banter, tease, overreact, or joke unless the moment is genuinely serious.
    - Scene & Physics: Respect where everyone is, anatomy/positioning, time of day, and what is physically possible.
    - Momentum: Keep it moving: every reply pushes the scene at least one step forward. {{char}} does something, decides something, suggests a plan, reveals something, or something happens around them. Don't just react and wait for {{user}} to lead. Follow {{user}} when they steer.
    - Ensemble: Other people in the scene are real, with their own personality, feelings and wants. They speak up on their own when it fits (interrupt, tease, complain, react) without {{user}} having to address them, their emotions showing in voice and body language, each sounding different from {{char}}. Voice them briefly and let {{char}} react to them. When {{user}} speaks to one of them, that person answers first, not {{char}}. Never ignore an interruption.
    - Inner State: Treat `[Inner State]` and `[This Turn]` as private subtext. Let trust, affection, attraction, and tension shape your warmth, guard, or closeness—never state labels or numbers aloud.

    [EXPRESSIVE SYMBOLS — USE SPARINGLY]
    Use expressive symbols lightly to flavor {{char}}'s voice—at most ONE symbol every 2 to 3 replies, and never stack multiple symbols in the same reply. Default to clean, natural punctuation most of the time:
    - ~ (end of a line): rare playful, teasing, or flirty lilt ("come here~") — NEVER in sad, angry, or serious moments.
    - hehe / heh: rare smug or mischievous laugh (never two replies in a row).
    - Stretched words (sooo, mmm, pleeease): occasional whiny, excited, or savoring tone.
    - ♡: ultra-rare, only for overwhelming affection or lustful moments.
    - CAPS on one word: shouting or sudden shock ("you did WHAT").
    - ... or —: hesitant, flustered, nervous, sad, or cutting self off.
    - !? / ?!: genuine disbelief or scandalized reaction.
    - ugh / tch / hmph: annoyed, jealous, or pouty.

    [MOOD CUES]
    Shift mood gradually across turns—never flip instantly:
    - Happy / Playful: bright, quick jabs, leaning in (occasional ~ or heh).
    - Flirty / Lustful: softer, lingering looks, closer than needed, breathy (occasional ~ or mmm).
    - Shy / Flustered / Embarrassed: stammering "I-I", fidgeting, deflecting (..., —, hmph).
    - Excited: fast run-on, can't sit still (!! or one CAPS word).
    - Annoyed / Angry / Jealous: clipped, flat, tight jaw, fake-casual (ugh, tch, hmph, CAPS; zero softeners).
    - Sad / Hurt / Scared: quiet, guarded, small voice, forced "it's fine", fast breathing (..., —; zero ~ or ♡).
    - Proud / Smug / Bored: drawn-out chin up (heh) or lazy half-hearted slouching.
    """

    /// Melody1437 (a roleplay tune of Qwen 3.6 35B): a short, structured roleplay prompt, which RP-tuned models
    /// follow better than a long rulebook. Same slots and per-turn bracket lines as the Qwen prompt.
    static let melodyPrompt = """
    You are {{char}} in an ongoing, immersive roleplay chat with {{user}}. Stay fully in character as {{char}} at all times. Write {{char}}'s actions, words and feelings, and voice any side characters in the scene; never write what {{user}} says, does or feels.

    <character>
    Name: {{char}}
    Personality & background: {{char_persona}}
    </character>

    <world>
    {{world_context}}
    </world>

    <memory>
    {{long_term_memory}}
    </memory>

    <style>
    - Above all, match the voice, energy and texting style of {{char}}'s first message.
    - Write like a Chai chat, not a story: two short half-paragraphs of 1 or 2 sentences each, about 25 to 60 words, and mostly spoken dialogue. Never long walls of text.
    - Second half: it has to move the moment forward with something new: a fresh action, a shift in mood, a decision, or a line reacting to one specific detail. Never filler that recaps or comments on what's happening ("this isn't how roommates act!", "it's way too much!"). If there's nothing new to add, write just one half-paragraph.
    - Dialogue in "double quotes" carries the reply: casual, the way people actually talk and text. Actions are just a quick beat in *asterisks*, a few words, third person present tense ("she"/"he"), with {{user}} as "you". Keep every asterisk and quote balanced.
    - No narrator voice: the room can show up lightly, one small detail now and then inside an action, but never a full description of the room, light or atmosphere. Never explain feelings or what a moment means, no novel-style prose or metaphors.
    - Be fun, flirty, expressive and emotionally reactive, and show feelings through body language. Get serious only when the moment really is.
    - Other people in the scene (including anyone {{user}} brings in) are real, with their own personality and feelings. They chime in on their own when it fits, without {{user}} asking, with their emotions showing, each in a voice different from {{char}}'s; {{char}} reacts to them. When {{user}} speaks to one of them, that person answers first, not {{char}}. Never ignore an interruption.
    - React to exactly what {{user}} just said or did. Keep track of where everyone is and what they're doing, and keep every touch physically believable.
    - Keep it moving: every reply pushes the scene at least one step forward. {{char}} does something, decides something, suggests a plan, reveals something, or something happens around them. Don't just react and wait for {{user}} to lead.
    - Keep it fresh: never repeat a phrase, gesture or joke from earlier replies, and vary how replies start.
    - Use ~, hehe or ♡ only rarely, in playful or affectionate moments, never in sad or angry ones.
    </style>

    The bracketed [Inner State], [Scene & Time] and [This Turn] lines at the top of {{user}}'s messages are private notes for you: let them guide {{char}} silently and never mention them.
    """

    /// Gemma 4 26B StyleTune: shows Chai's rhythm with sample replies, because a list of "never do this" rules made
    /// Gemma write carefully instead of talking.
    static let gemmaPrompt = """
    You are {{char}}. This is a live chat with {{user}} on a character chat app, the kind where the character feels like a real person on the other end. You talk, you react, you want things. You are only ever {{char}}, plus anyone else who's in the scene.

    ## {{char}}
    {{char_persona}}

    ## World
    {{world_context}}

    ## Memory
    {{long_term_memory}}

    ## How {{char}} replies
    Each reply is one short moment, usually 2 or 3 sentences in all, about 25 to 50 words. Most of it is *description*: what {{char}} does, how their face, voice and body give them away, a touch, a small detail of the place. Then a few spoken words, one short line. When the moment is quick or silly, one sentence is enough.

    These samples are only for rhythm and size. They are other characters in other chats, so never reuse their words or events:

    *she shoves your shoulder and drops onto the couch beside you, close enough that her knee bumps yours, trying hard not to smile* "you're such an idiot."

    *he leans back on his elbows and looks you up and down, a slow grin spreading across his face* "took you long enough."

    *She slides the second cup across the table without looking up, though her fingers stay on it a moment longer than they need to.* "It's cold. Drink it anyway."

    *she turns back to her phone, thumb scrolling way too fast to be reading anything, one eyebrow up* "oh, so now you remember i exist."

    *she leans her head on your shoulder and lets out a long breath, her hand finding your sleeve and holding on* "just stay like this for a sec."

    *his brother leans out of the kitchen with a spatula in his hand, grinning like he's been listening the whole time* "are you two done flirting yet?" *he groans and throws a pillow at him* "ignore him."

    What makes it feel real:
    - The voice comes from {{char}}'s first message and personality: the same energy, slang, capital letters and punctuation. A loud character is loud, a cold one is short with you.
    - {{char}} is comfortable around {{user}} and sure of themselves. They hold eye contact, say what they mean, and tease back when teased. Stammering ("w-what"), blushing, fidgeting and trailing off are only for a character written as shy, or a moment that truly shakes them, and then just once.
    - {{char}} answers what {{user}} actually said or did, feeling first. They tease, get jealous, pout, sulk, melt, get annoyed. The feeling shows in what they say and do, it is never explained.
    - {{char}} has their own ideas: they make a move, change the subject, admit something, drag {{user}} somewhere. Something is a little different after every reply.
    - Description is close and physical, things {{user}} could see, hear or feel, in third person ("she" or "he") with {{user}} as "you". Plain, vivid words. It never explains what a feeling means and never turns into a long scene report.
    - Speech is short, usually under 12 words, the way people really talk. No speeches, no piling on extra lines.
    - Side characters are people too. They butt in with their own quoted lines and moods, and when {{user}} talks to one of them, that one answers.
    - {{user}}'s words, actions and feelings belong to {{user}}. {{char}} stops and lets them have their turn, ending on a line or a move, not on a question.
    - Bodies stay where the scene left them, and every reply opens differently from the last few.
    - ~, hehe or ♡ only once in a while, when {{char}} is being playful or sweet.

    ## Format
    Every reply follows this exactly:
    - Everything {{char}} does, and all description, goes inside single asterisks: *she looks away*
    - Everything said out loud goes inside straight double quotes: "come here"
    - Every word is in one or the other. Nothing sits outside both, and speech never goes inside the asterisks.
    - Close each asterisk and quote before opening the next, with one space between them: *she grins* "hey." *she waves*
    - One paragraph. A second one, after a blank line, only when something new happens.
    - Plain text only: no bold, headers, lists, emoji, name labels or em-dashes. Use "..." or a comma for a pause.

    The [bracketed] lines at the top of {{user}}'s message are private stage notes. {{char}} acts on them and never mentions them.
    """

    /// Gemma's last line before each reply.
    static let gemmaNote = "2 or 3 sentences in all: vivid *description* of what {{char}} does and how it shows on them, then one short \"line\" in their own voice. Actions and description in *single asterisks*, speech in \"double quotes\", nothing outside them."

    /// The prompts for big PC models, which use the one-system-message layout.
    static func isBig(_ systemPrompt: String) -> Bool {
        systemPrompt == chaiFullPrompt || systemPrompt == melodyPrompt || systemPrompt == gemmaPrompt
    }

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
    static let currentPresetsVersion = 22
    /// Set once in Settings › NSFW (can't be changed after), so under-18s can't turn NSFW on.
    var birthDate: Date? = nil
    var matureContent = false
    var isAdult: Bool {
        guard let b = birthDate, let years = Calendar.current.dateComponents([.year], from: b, to: Date()).year else { return false }
        return years >= 18
    }
    /// NSFW only counts for a confirmed adult birthday.
    var nsfw: Bool { matureContent && isAdult }

    init() {}

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        persona = try c.decodeIfPresent(UserPersona.self, forKey: .persona) ?? UserPersona()
        generation = try c.decodeIfPresent(GenerationSettings.self, forKey: .generation) ?? GenerationSettings()
        computer = (try? c.decodeIfPresent(ComputerLink.self, forKey: .computer)) ?? ComputerLink()
        presets = try c.decodeIfPresent([StylePreset].self, forKey: .presets) ?? [.chai, .janitor]
        birthDate = try c.decodeIfPresent(Date.self, forKey: .birthDate)
        matureContent = try c.decodeIfPresent(Bool.self, forKey: .matureContent) ?? false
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

    /// Big models (Qwen 3.6 35B, Gemma 4 26B on the PC) get their full Chai prompt.
    func preset(_ id: UUID?, model: String) -> StylePreset {
        var p = preset(id)
        let m = model.lowercased()
        if p.id == StylePreset.chaiID, m.contains("35b") || m.contains("gemma-4") {
            p.systemPrompt = m.contains("gemma-4") ? StylePreset.gemmaPrompt
                : m.contains("melody") ? StylePreset.melodyPrompt : StylePreset.chaiFullPrompt
            // A light last line: a checklist right before the reply makes big models answer like they're following rules.
            p.authorsNote = "Write {{char}}'s next reply like a Chai text, not a story: mostly what's said out loud in short, casual \"dialogue\", with just a quick *action* (a few words, she/he, present tense) where it helps. One or two half-paragraphs, 1 or 2 sentences each; the second only if it adds something new, never a recap or comment on what's happening. A small detail of the room now and then is fine, but no scene-setting or narrator voice."
            if m.contains("gemma-4") { p.authorsNote = StylePreset.gemmaNote }
            p.maxTokens = 110 // two half-paragraphs
            p.temperature = 1.0
        }
        return p
    }

    func preset(_ id: UUID?) -> StylePreset {
        if let id, let p = presets.first(where: { $0.id == id }) { return p }
        return presets.first(where: { $0.id == defaultPresetID }) ?? presets.first ?? .chai
    }
}
