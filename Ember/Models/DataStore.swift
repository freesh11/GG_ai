import Foundation
import Observation
import SwiftUI
import UIKit

/// Holds characters, chats and settings, and saves them as JSON in Application Support.
@MainActor @Observable
final class DataStore {
    var characters: [CharacterCard] = []
    var chats: [UUID: Chat] = [:]
    var settings = AppSettings() { didSet { scheduleSave(settingsOnly: true) } }

    private let root: URL
    private let avatarDir: URL
    private let chatDir: URL
    @ObservationIgnored private var saveTask: Task<Void, Never>?
    @ObservationIgnored private var dirtyChats: Set<UUID> = []
    @ObservationIgnored private var charactersDirty = false
    @ObservationIgnored private var settingsDirty = false
    /// Saves are written here, one after another, so a long chat never holds up the screen.
    private let saveQueue = DispatchQueue(label: "ember.save", qos: .utility)

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = base.appendingPathComponent("Ember", isDirectory: true)
        avatarDir = root.appendingPathComponent("Avatars", isDirectory: true)
        chatDir = root.appendingPathComponent("Chats", isDirectory: true)
        for d in [root, avatarDir, chatDir] {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        load()
        preloadAvatars()
    }

    // MARK: Loading / saving

    private func load() {
        let dec = JSONDecoder()
        if let d = try? Data(contentsOf: root.appendingPathComponent("characters.json")),
           let c = try? dec.decode([CharacterCard].self, from: d) {
            characters = c
        }
        if let d = try? Data(contentsOf: root.appendingPathComponent("settings.json")),
           let s = try? dec.decode(AppSettings.self, from: d) {
            settings = s
        }
        settingsDirty = false
        for c in characters {
            let url = chatDir.appendingPathComponent("\(c.id.uuidString).json")
            if let d = try? Data(contentsOf: url), var chat = try? dec.decode(Chat.self, from: d) {
                chat.messages = chat.messages.compactMap { message in
                    guard message.role == .character else { return message }
                    var m = message
                    m.swipes = m.swipes.map { TextUtil.stripNotes($0) }
                    let kept = m.swipes.filter { !$0.isEmpty }
                    if kept.count < m.swipes.count {
                        m.selected = m.swipes.prefix(m.selected).filter { !$0.isEmpty }.count
                        m.selected = min(m.selected, max(0, kept.count - 1))
                        m.swipes = kept
                    }
                    return kept.isEmpty ? nil : m
                }
                chats[c.id] = chat
            }
        }
    }

    private func scheduleSave(settingsOnly: Bool = false, chat: UUID? = nil, characters chars: Bool = false) {
        if settingsOnly { settingsDirty = true }
        if let chat { dirtyChats.insert(chat) }
        if chars { charactersDirty = true }
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 600_000_000)
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    /// `wait`: don't return until it's on disk (iOS may freeze the app right after).
    func flush(wait: Bool = false) {
        let cards = charactersDirty ? characters : nil
        let prefs = settingsDirty ? settings : nil
        let changed = dirtyChats.map { ($0, chats[$0]) }
        charactersDirty = false; settingsDirty = false; dirtyChats = []
        let root = self.root, chatDir = self.chatDir
        saveQueue.async {
            let enc = JSONEncoder()
            if let cards, let d = try? enc.encode(cards) {
                try? d.write(to: root.appendingPathComponent("characters.json"), options: .atomic)
            }
            if let prefs, let d = try? enc.encode(prefs) {
                try? d.write(to: root.appendingPathComponent("settings.json"), options: .atomic)
            }
            for (id, chat) in changed {
                let url = chatDir.appendingPathComponent("\(id.uuidString).json")
                if let chat {
                    if let d = try? enc.encode(chat) { try? d.write(to: url, options: .atomic) }
                } else {
                    try? FileManager.default.removeItem(at: url)
                }
            }
        }
        if wait { saveQueue.sync {} }
    }

    // MARK: Characters

    func character(_ id: UUID) -> CharacterCard? { characters.first { $0.id == id } }

    func upsert(_ card: CharacterCard) {
        if let i = characters.firstIndex(where: { $0.id == card.id }) {
            characters[i] = card
        } else {
            characters.insert(card, at: 0)
        }
        scheduleSave(characters: true)
    }

    func delete(_ id: UUID) {
        characters.removeAll { $0.id == id }
        chats[id] = nil
        try? FileManager.default.removeItem(at: avatarURL(id))
        scheduleSave(chat: id, characters: true)
    }

    func avatarURL(_ id: UUID) -> URL { avatarDir.appendingPathComponent("\(id.uuidString).png") }

    func setAvatar(_ data: Data?, for id: UUID) {
        if let data { try? data.write(to: avatarURL(id), options: .atomic) }
        else { try? FileManager.default.removeItem(at: avatarURL(id)) }
        avatarCache.removeObject(forKey: id.uuidString as NSString)
        avatarVersion += 1
    }

    /// Bumped when avatars change so views reload images.
    var avatarVersion = 0

    // Card pictures are big files, so each is read once, in the background, and kept shrunk to avatar size.
    private let avatarCache = NSCache<NSString, UIImage>()

    func cachedAvatar(_ id: UUID) -> UIImage? { avatarCache.object(forKey: id.uuidString as NSString) }

    func loadAvatar(_ id: UUID) async -> UIImage? {
        if let hit = cachedAvatar(id) { return hit }
        let url = avatarURL(id)
        let img = await Task.detached(priority: .userInitiated) { () -> UIImage? in
            guard let full = UIImage(contentsOfFile: url.path) else { return nil }
            // 300px on the short side covers the largest avatar (96pt at 3x).
            let scale = min(1, 300 / max(1, min(full.size.width, full.size.height)))
            return full.preparingThumbnail(of: CGSize(width: full.size.width * scale, height: full.size.height * scale)) ?? full
        }.value
        if let img { avatarCache.setObject(img, forKey: id.uuidString as NSString) }
        return img
    }

    /// Reads the pictures while the calculator is up, so the list opens with them already there.
    private func preloadAvatars() {
        let ids = sortedCharacters.prefix(60).map(\.id)
        Task { for id in ids { _ = await loadAvatar(id) } }
    }

    // MARK: Chats

    func chat(for card: CharacterCard) -> Chat {
        if let c = chats[card.id] { return c }
        var c = Chat(characterID: card.id)
        c.presetID = card.presetID
        if !card.greetings.isEmpty {
            var greet = ChatMessage(role: .character, text: card.greetings[0])
            greet.swipes = card.greetings
            c.messages = [greet]
        }
        chats[card.id] = c
        scheduleSave(chat: card.id)
        return c
    }

    func updateChat(_ chat: Chat) {
        var c = chat
        c.updatedAt = Date()
        chats[chat.characterID] = c
        scheduleSave(chat: chat.characterID)
    }

    func resetChat(for card: CharacterCard) {
        let keepPreset = chats[card.id]?.presetID ?? card.presetID
        let keepNote = chats[card.id]?.authorsNote ?? ""
        let keepPace = chats[card.id]?.pace
        chats[card.id] = nil
        var c = chat(for: card)
        c.presetID = keepPreset
        c.authorsNote = keepNote
        c.pace = keepPace
        updateChat(c)
    }

    // MARK: Reply feedback

    /// Thumbed-down replies, as readable text to share when the prompt needs fixing.
    var feedbackURL: URL { root.appendingPathComponent("Reply feedback.txt") }
    private(set) var feedbackCount = 0

    func addFeedback(_ entry: String) {
        var all = (try? Data(contentsOf: feedbackURL)) ?? Data()
        all.append(Data((entry + "\n\n----\n\n").utf8))
        try? all.write(to: feedbackURL, options: .atomic)
        feedbackCount += 1
    }

    func lastActivity(_ id: UUID) -> Date { chats[id]?.updatedAt ?? character(id)?.createdAt ?? .distantPast }

    var sortedCharacters: [CharacterCard] {
        characters.sorted {
            if $0.pinned != $1.pinned { return $0.pinned }
            return lastActivity($0.id) > lastActivity($1.id)
        }
    }

    /// Adds an imported card (and its picture) as a new character. Returns its id.
    @discardableResult
    func addImported(_ r: CardImporter.Result) -> UUID {
        var card = r.card
        card.presetID = nil
        upsert(card)
        if let png = r.avatarPNG { setAvatar(png, for: card.id) }
        return card.id
    }

    func togglePin(_ id: UUID) {
        guard var c = character(id) else { return }
        c.pinned.toggle()
        upsert(c)
    }

    /// Copies a character (without the chat), including the avatar.
    func duplicate(_ id: UUID) {
        guard var c = character(id) else { return }
        let oldID = c.id
        c.id = UUID()
        c.name += " (copy)"
        c.pinned = false
        c.createdAt = Date()
        upsert(c)
        if let data = try? Data(contentsOf: avatarURL(oldID)) { setAvatar(data, for: c.id) }
    }
}
