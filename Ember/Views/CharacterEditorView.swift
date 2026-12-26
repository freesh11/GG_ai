import SwiftUI
import UIKit
import PhotosUI

struct CharacterEditorView: View {
    @Environment(DataStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @Environment(\.appFont) private var font
    @State var card: CharacterCard
    @State private var photoItem: PhotosPickerItem? = nil
    @State private var newAvatar: Data? = nil
    @State private var newAvatarImage: UIImage? = nil
    @State private var greetingsText = ""
    /// As opened, to tell whether anything changed.
    @State private var original: CharacterCard? = nil
    @State private var closed = false

    /// Leaving the app locks it and closes this sheet, so unsaved edits wait here until you open it again.
    private struct Unsaved { let card: CharacterCard, greetings: String, avatar: Data?, image: UIImage?, isNew: Bool }
    private static var unsaved: Unsaved?

    private var isNew: Bool { store.character(card.id) == nil }
    private var changed: Bool {
        guard let original else { return false }
        return card != original || newAvatar != nil || greetingsText != CharacterEditorView.joined(original)
    }
    private static func joined(_ c: CharacterCard) -> String { c.alternateGreetings.joined(separator: "\n---\n") }

    var body: some View {
        NavigationStack {
            CardPage(barRoom: false) {
                HStack(spacing: 18) {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        ZStack(alignment: .bottomTrailing) {
                            if let newAvatarImage {
                                Image(uiImage: newAvatarImage).resizable().scaledToFill()
                                    .frame(width: 92, height: 92).clipShape(Circle())
                            } else {
                                AvatarView(characterID: card.id, name: card.name, size: 92)
                            }
                            Image(systemName: "camera.fill").font(.system(size: 14, weight: .bold)).foregroundStyle(Theme.ground)
                                .frame(width: 34, height: 34)
                                .background(Theme.scarlet, in: Circle())
                                .overlay(Circle().stroke(Theme.ground, lineWidth: 4))
                                .offset(x: 4, y: 4)
                        }
                    }
                    .accessibilityLabel("Change picture")
                    TextField("Name", text: $card.name)
                        .font(font.display(.title))
                        .frame(minHeight: 50)
                        .overlay(alignment: .bottom) { CardDivider() }
                }
                .frame(maxWidth: .infinity)

                CardGroup(title: "Who they are") {
                    MultilineField(title: "Description", text: $card.description, minLines: 4,
                                   prompt: "Appearance, background, how they talk…")
                    CardDivider()
                    MultilineField(title: "Personality", text: $card.personality, prompt: "Short summary of traits")
                    CardDivider()
                    MultilineField(title: "Scenario", text: $card.scenario, prompt: "Where and how the chat starts")
                }

                CardGroup(title: "Greeting", footer: "Tip: end the greeting on an action or statement, not a question like “ready?”. The model copies how it ends.") {
                    MultilineField(title: "First message", text: $card.firstMessage, minLines: 3)
                    CardDivider()
                    MultilineField(title: "Alternate greetings (separate with a line containing only ---)",
                                   text: $greetingsText, minLines: 2)
                }

                CardGroup(title: "Style examples", footer: "Short sample exchanges. The model copies their length and tone.") {
                    MultilineField(title: "Example messages", text: $card.exampleMessages, minLines: 3,
                                   prompt: "{{user}}: hi\n{{char}}: *looks up* oh, hey.")
                }

                CardGroup(title: "Style") {
                    PickerRow(title: "Reply style", selection: $card.presetID) {
                        Text("App default").tag(UUID?.none)
                        ForEach(store.settings.presets) { p in Text(p.name).tag(UUID?.some(p.id)) }
                    }
                    CardDivider()
                    MultilineField(title: "Extra system prompt (from card)", text: $card.systemPrompt)
                    CardDivider()
                    MultilineField(title: "Post-history instructions (sent right before each reply)",
                                   text: $card.postHistoryInstructions)
                }

                CardGroup(title: card.lorebook.isEmpty ? "Lorebook" : "Lorebook (\(card.lorebook.count))") {
                    ForEach($card.lorebook) { $entry in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 10) {
                                TextField("Keys, comma separated", text: Binding(
                                    // Kept exactly as typed (tidied on Save): tidying each letter ate the comma, so a second key couldn't be typed.
                                    get: { entry.keys.joined(separator: ",") },
                                    set: { entry.keys = $0.components(separatedBy: ",") }))
                                TextField("Content", text: $entry.content, axis: .vertical).lineLimit(2...10)
                                Toggle("Always on", isOn: $entry.constant)
                                Toggle("Enabled", isOn: $entry.enabled)
                                Button("Delete entry", role: .destructive) {
                                    card.lorebook.removeAll { $0.id == entry.id }
                                }
                                .buttonStyle(CardRowButton())
                            }
                            .padding(.top, 8)
                        } label: {
                            Text(entry.keys.first { !$0.isEmpty } ?? "Entry").lineLimit(1).foregroundStyle(Color.primary)
                                .frame(maxWidth: .infinity, minHeight: 28, alignment: .leading)
                        }
                        .cardRowPadding()
                        CardDivider()
                    }
                    Button { card.lorebook.append(LoreEntry(keys: ["keyword"], content: "")) } label: {
                        Label("Add lorebook entry", systemImage: "plus")
                    }
                    .buttonStyle(CardRowButton())
                }

                if !card.creatorNotes.isEmpty {
                    CardGroup(title: "Creator notes") {
                        Text(card.creatorNotes).font(.footnote).foregroundStyle(.secondary).cardRowPadding()
                    }
                }
            }
            .navigationTitle(isNew ? "New Character" : "Edit Character")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { closed = true; dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(card.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                guard original == nil else { CharacterEditorView.unsaved = nil; return }
                original = card
                greetingsText = CharacterEditorView.joined(card)
                if let u = CharacterEditorView.unsaved, u.card.id == card.id || (u.isNew && isNew) {
                    card = u.card; greetingsText = u.greetings; newAvatar = u.avatar; newAvatarImage = u.image
                }
                CharacterEditorView.unsaved = nil
            }
            .onDisappear {
                if !closed && changed {
                    CharacterEditorView.unsaved = Unsaved(card: card, greetings: greetingsText, avatar: newAvatar, image: newAvatarImage, isNew: isNew)
                }
            }
            .interactiveDismissDisabled(changed) // a stray swipe down can't throw your edits away
            .onChange(of: photoItem) { _, item in
                Task {
                    if let data = try? await item?.loadTransferable(type: Data.self),
                       let img = UIImage(data: data) {
                        newAvatar = squarePNG(img)
                        newAvatarImage = newAvatar.flatMap(UIImage.init(data:))
                    }
                }
            }
        }
    }

    private func save() {
        card.alternateGreetings = greetingsText
            .components(separatedBy: "\n---\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        for i in card.lorebook.indices {
            card.lorebook[i].keys = card.lorebook[i].keys.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        }
        store.upsert(card)
        if let newAvatar { store.setAvatar(newAvatar, for: card.id) }
        closed = true
        dismiss()
    }

    private func squarePNG(_ img: UIImage) -> Data? {
        let side: CGFloat = 512
        let renderer = UIGraphicsImageRenderer(size: CGSize(width: side, height: side))
        let out = renderer.image { _ in
            let scale = max(side / img.size.width, side / img.size.height)
            let w = img.size.width * scale, h = img.size.height * scale
            img.draw(in: CGRect(x: (side - w) / 2, y: (side - h) / 2, width: w, height: h))
        }
        return out.pngData()
    }
}
