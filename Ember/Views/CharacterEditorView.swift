import SwiftUI
import UIKit
import PhotosUI

struct CharacterEditorView: View {
    @EnvironmentObject var store: DataStore
    @Environment(\.dismiss) private var dismiss
    @State var card: CharacterCard
    @State private var photoItem: PhotosPickerItem? = nil
    @State private var newAvatar: Data? = nil
    @State private var greetingsText = ""

    var body: some View {
        NavigationStack {
            CardPage(barRoom: false) {
                VStack(spacing: 14) {
                    PhotosPicker(selection: $photoItem, matching: .images) {
                        ZStack(alignment: .bottomTrailing) {
                            if let newAvatar, let img = UIImage(data: newAvatar) {
                                Image(uiImage: img).resizable().scaledToFill()
                                    .frame(width: 96, height: 96).clipShape(Circle())
                            } else {
                                AvatarView(characterID: card.id, name: card.name, size: 96)
                            }
                            Image(systemName: "camera.circle.fill").font(.title2)
                                .foregroundStyle(.white, Theme.scarlet)
                        }
                    }
                    .accessibilityLabel("Change picture")
                    TextField("Name", text: $card.name)
                        .font(.title3.bold())
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 18)
                        .frame(minHeight: 50)
                        .background(Theme.card, in: Capsule())
                        .overlay(Capsule().stroke(Theme.cardBorder, lineWidth: 0.5))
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

                CardGroup(title: card.lorebook.isEmpty ? "Lorebook" : "Lorebook (\(card.lorebook.count) entries)") {
                    ForEach($card.lorebook) { $entry in
                        DisclosureGroup {
                            VStack(alignment: .leading, spacing: 10) {
                                TextField("Keys, comma separated", text: Binding(
                                    get: { entry.keys.joined(separator: ", ") },
                                    set: { entry.keys = $0.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) } }))
                                TextField("Content", text: $entry.content, axis: .vertical).lineLimit(2...10)
                                Toggle("Always on", isOn: $entry.constant)
                                Toggle("Enabled", isOn: $entry.enabled)
                                Button("Delete entry", role: .destructive) {
                                    card.lorebook.removeAll { $0.id == entry.id }
                                }
                            }
                            .padding(.top, 8)
                        } label: {
                            Text(entry.keys.first ?? "Entry").lineLimit(1).foregroundStyle(.primary)
                        }
                        .cardRowPadding()
                        CardDivider()
                    }
                    Button("Add lorebook entry") { card.lorebook.append(LoreEntry(keys: ["keyword"], content: "")) }
                        .buttonStyle(CardRowButton())
                }

                if !card.creatorNotes.isEmpty {
                    CardGroup(title: "Creator notes") {
                        Text(card.creatorNotes).font(.footnote).foregroundStyle(.secondary).cardRowPadding()
                    }
                }
            }
            .navigationTitle(store.character(card.id) == nil ? "New Character" : "Edit Character")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(card.name.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .onAppear {
                greetingsText = card.alternateGreetings.joined(separator: "\n---\n")
            }
            .onChange(of: photoItem) { _, item in
                Task {
                    if let data = try? await item?.loadTransferable(type: Data.self),
                       let img = UIImage(data: data) {
                        newAvatar = squarePNG(img)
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
        store.upsert(card)
        if let newAvatar { store.setAvatar(newAvatar, for: card.id) }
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
