import Foundation
import SwiftUI
import UIKit

/// Holds characters, chats and settings, and saves them as JSON in Application Support.
@MainActor
final class DataStore: ObservableObject {
    @Published var characters: [CharacterCard] = []
    @Published var chats: [UUID: Chat] = [:]
    @Published var settings = AppSettings() { didSet { scheduleSave(settingsOnly: true) } }

    private let root: URL
    private let avatarDir: URL
    private let chatDir: URL
    private var saveTask: Task<Void, Never>?
    private var dirtyChats: Set<UUID> = []
    private var charactersDirty = false
    private var settingsDirty = false

    init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        root = base.appendingPathComponent("Ember", isDirectory: true)
        avatarDir = root.appendingPathComponent("Avatars", isDirectory: true)
        chatDir = root.appendingPathComponent("Chats", isDirectory: true)
        for d in [root, avatarDir, chatDir] {
            try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        }
        load()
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
            if let d = try? Data(contentsOf: url), let chat = try? dec.decode(Chat.self, from: d) {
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

    func flush() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted]
        if charactersDirty, let d = try? enc.encode(characters) {
            try? d.write(to: root.appendingPathComponent("characters.json"), options: .atomic)
        }
        if settingsDirty, let d = try? enc.encode(settings) {
            try? d.write(to: root.appendingPathComponent("settings.json"), options: .atomic)
        }
        for id in dirtyChats {
            let url = chatDir.appendingPathComponent("\(id.uuidString).json")
            if let chat = chats[id], let d = try? enc.encode(chat) {
                try? d.write(to: url, options: .atomic)
            } else {
                try? FileManager.default.removeItem(at: url)
            }
        }
        charactersDirty = false; settingsDirty = false; dirtyChats = []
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
        avatarVersion += 1
    }

    /// Bumped when avatars change so views reload images.
    @Published var avatarVersion = 0

    // Avatars are drawn in every chat row and redrawn on every streamed word, so decode each file once, shrunk to avatar size.
    private let avatarCache = NSCache<NSString, UIImage>()
    private var avatarMissing = Set<String>()

    func avatarImage(_ id: UUID) -> UIImage? {
        let key = "\(id.uuidString)-\(avatarVersion)"
        if let hit = avatarCache.object(forKey: key as NSString) { return hit }
        if avatarMissing.contains(key) { return nil }
        guard let full = UIImage(contentsOfFile: avatarURL(id).path) else { avatarMissing.insert(key); return nil }
        // 300px on the short side covers the largest avatar (96pt at 3x).
        let scale = min(1, 300 / max(1, min(full.size.width, full.size.height)))
        let img = full.preparingThumbnail(of: CGSize(width: full.size.width * scale, height: full.size.height * scale)) ?? full
        avatarCache.setObject(img, forKey: key as NSString)
        return img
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
        chats[card.id] = nil
        var c = chat(for: card)
        c.presetID = keepPreset
        c.authorsNote = keepNote
        updateChat(c)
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
