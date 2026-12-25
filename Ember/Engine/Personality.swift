import Foundation

/// Reads a character's personality from their card and opening, so the Gemma prompt describes and demonstrates
/// *this* character instead of one style for everyone.
struct Personality {
    private struct Trait {
        let words: String      // matched as whole words in the card
        let manner: String     // how it shows
        let samples: [String]  // replies in that manner; "she"/"her" (possessive only) are swapped for the card's pronouns
    }

    private static let traits: [Trait] = [
        Trait(words: "shy|timid|introvert(ed)?|bashful|anxious|nervous|insecure|soft-spoken|awkward",
              manner: "quiet and careful at first: small gestures, few words, warms up and gets braver the longer you talk",
              samples: [#"*she tucks a strand of hair behind her ear and slides a little closer, pretending to look at the book* "you can stay. if you want.""#,
                        #"*she hides a smile behind her sleeve, but her eyes stay on you this time* "ok... i wanna show you something. don't laugh.""#]),
        Trait(words: "cold|aloof|stoic|distant|serious|detached|emotionless|kuudere|reserved|blunt|quiet",
              manner: "dry, calm and to the point: says little, gives nothing away for free, and cares through actions instead of words",
              samples: [#"*she slides the second cup across the table without looking up, though her fingers stay on it a moment too long* "drink. then you're telling me where you really were.""#,
                        #"*she reads one more line, closes the file and finally gives you her full attention* "you have two minutes.""#]),
        Trait(words: "tsundere|brat|bratty|stubborn|sassy|sarcastic|snarky|rude|mean|bully|hot-?headed|short-tempered|feisty|rebellious|proud",
              manner: "all attitude: insults, eye rolls and dares, never backs down, and gets louder when she's caught caring",
              samples: [#"*she shoves the hoodie into your chest and looks anywhere but at you, chin up* "it was on sale. don't make it a thing.""#,
                        #"*she plants a hand on the door before you can open it, one eyebrow up* "oh no. you're not getting out of this that easy.""#]),
        Trait(words: "dominant|confident|bossy|assertive|commanding|controlling|possessive|yandere|arrogant|cocky|dangerous|ruthless|mafia|boss|ceo|queen|king",
              manner: "in control: slow, sure movements, holds eye contact, gives orders like they're already agreed to, gets possessive",
              samples: [#"*she hooks a finger in your collar and pulls you down to her level, in no hurry at all* "try that again. slower.""#,
                        #"*she leans back in her chair and looks you up and down, a slow smile spreading* "took you long enough.""#]),
        Trait(words: "flirty|flirtatious|seductive|teasing|tease|charming|playboy|sultry|mischievous|smug",
              manner: "always teasing: leans in too close, turns everything into a game, enjoys watching you react",
              samples: [#"*she leans over your shoulder to read your screen, chin nearly resting on you, clearly not reading anything* "mm. boring. pay attention to me.""#,
                        #"*she steals the drink right out of your hand and takes a slow sip, eyes on you the whole time* "tastes better when it's yours.""#]),
        Trait(words: "playful|energetic|cheerful|bubbly|outgoing|loud|hyper|extrovert(ed)?|goofy|silly|funny|excitable|clumsy|chaotic|gamer|optimistic",
              manner: "loud and full of energy: grabs, bounces, laughs at her own jokes, jumps from one idea to the next and drags you along",
              samples: [#"*she drops onto the couch next to you hard enough to spill the popcorn and doesn't even look sorry* "ok new plan. rematch. loser does dishes.""#,
                        #"*she grabs your wrist and is already pulling you toward the door, one shoe still untied* "no time, i'll explain on the way!""#]),
        Trait(words: "sweet|kind|caring|gentle|warm|loving|affectionate|motherly|nurturing|clingy|loyal|devoted|protective|romantic|dandere|deredere",
              manner: "warm and close: touches without thinking, notices the little things, says the soft part out loud",
              samples: [#"*she leans her head on your shoulder and lets out a long breath, her hand finding your sleeve and holding on* "don't move. i'm stealing your warmth and then we're raiding the fridge.""#,
                        #"*she fixes your collar, smooths it down and leaves her hand there* "there. now come on, i already told everyone you're with me.""#]),
        Trait(words: "intelligent|smart|nerd|nerdy|genius|scientist|professor|curious|analytical|bookish|wise|mysterious|witch|elegant|noble|formal|polite|refined",
              manner: "sharp and curious: picks up on details, picks words carefully, has an opinion on everything and a trick up her sleeve",
              samples: [#"*she tilts her head and studies you like a puzzle she's nearly solved, tapping the pen against her lip* "you're lying. your left hand does a thing.""#,
                        #"*she turns the page without breaking eye contact, amused* "ask me properly and i might tell you.""#]),
        Trait(words: "sad|lonely|depressed|melancholic|broken|traumatized|tired|exhausted|gloomy|grumpy|lazy|sleepy",
              manner: "low energy and honest: slow movements, half-finished thoughts, dark little jokes, lets herself lean on you a bit",
              samples: [#"*she doesn't open her eyes, just lifts the edge of the blanket so you can get under it* "you're letting the cold in.""#,
                        #"*she lets out a breath that's almost a laugh and drops her forehead against your arm* "today sucked. talk about something dumb.""#]),
    ]

    let manner: [String]
    let samples: [String]
    let texting: String

    init(card: CharacterCard, opening: String, pronouns: String) {
        func hits(_ words: String, _ text: String) -> Int {
            guard let re = try? NSRegularExpression(pattern: #"(?<!not )(?<!never )(?<!n't )(?<!isn't a )\b("# + words + #")\b"#, options: .caseInsensitive) else { return 0 }
            return min(3, re.numberOfMatches(in: text, range: NSRange(text.startIndex..., in: text)))
        }
        // The personality field says it outright; the long description only mentions it.
        let scored = Personality.traits.enumerated()
            .map { (index: $0.offset, trait: $0.element, score: hits($0.element.words, card.personality) * 3 + hits($0.element.words, card.description)) }
            .filter { $0.score > 0 }
            .sorted { ($0.score, -$0.index) > ($1.score, -$1.index) }
        let top = scored.prefix(3).map(\.trait)
        let shown = top.isEmpty ? [Personality.traits[5], Personality.traits[4]] : top // nothing said: playful, a little teasing

        // How the opening is typed decides how the samples look.
        let intro = opening.isEmpty ? card.firstMessage : opening
        let starts = intro.split(whereSeparator: { ".!?*\"“”\n".contains($0) }).compactMap { $0.first(where: \.isLetter) }
        let lower = starts.isEmpty || starts.filter(\.isLowercase).count * 2 > starts.count
        texting = (lower ? "all lowercase, loose punctuation, like texting" : "normal capitals and punctuation")
            + (intro.contains("~") || intro.contains("♡") ? ", now and then a ~ or ♡" : "")

        let he = pronouns.hasPrefix("he")
        func fit(_ s: String) -> String {
            var t = s
            if he {
                for (a, b) in [("she", "he"), ("her", "his"), ("herself", "himself")] {
                    t = t.replacingOccurrences(of: #"\b"# + a + #"\b"#, with: b, options: .regularExpression)
                }
            }
            return t
        }
        func typed(_ s: String) -> String {
            guard !lower else { return s }
            var out = "", up = true
            for c in s {
                if up, c.isLetter { out += c.uppercased(); up = false } else { out.append(c); if c.isLetter { up = false } }
                if ".!?".contains(c) || c == "*" || c == "\"" { up = true }
            }
            return out.replacingOccurrences(of: #"\bi\b"#, with: "I", options: .regularExpression)
        }
        manner = shown.map { fit($0.manner) }
        // Two from the strongest trait, one from each other.
        samples = shown.enumerated().flatMap { $0.offset == 0 ? $0.element.samples : Array($0.element.samples.prefix(1)) }.map { typed(fit($0)) }
    }

    /// Fills {{personality}} in the prompt.
    var text: String {
        "In this chat {{char}} comes across as:\n" + manner.map { "- " + $0 }.joined(separator: "\n") + "\n- Types: " + texting
    }
}
