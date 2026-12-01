import SwiftUI
import UniformTypeIdentifiers

struct CharacterListView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var models: ModelManager
    var openModels: () -> Void

    @State private var path: [UUID] = []
    @State private var showImporter = false
    @State private var editing: CharacterCard? = nil
    @State private var importError: String? = nil
    @State private var pendingDelete: CharacterCard? = nil

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if models.url(for: store.settings.selectedModelFile) == nil {
                    Section {
                        Button(action: openModels) {
                            Label("Pick or download a model first", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(.orange)
                        }
                    }
                }
                ForEach(store.sortedCharacters) { card in
                    NavigationLink(value: card.id) {
                        row(card)
                    }
                    .swipeActions {
                        Button(role: .destructive) { pendingDelete = card } label: { Label("Delete", systemImage: "trash") }
                        Button { editing = card } label: { Label("Edit", systemImage: "pencil") }.tint(.gray)
                    }
                }
            }
            .overlay {
                if store.characters.isEmpty {
                    ContentUnavailableView {
                        Label("No characters yet", systemImage: "person.crop.circle.badge.plus")
                    } description: {
                        Text("Import a character card (PNG or JSON from Chub or SillyTavern), or make your own.")
                    } actions: {
                        Button("Import card") { showImporter = true }.buttonStyle(.borderedProminent)
                        Button("Create character") { editing = CharacterCard() }
                    }
                }
            }
            .navigationTitle("Chats")
            .navigationDestination(for: UUID.self) { id in
                ChatView(characterID: id, store: store, models: models)
            }
            .toolbar {
                Menu {
                    Button { showImporter = true } label: { Label("Import card (PNG/JSON)", systemImage: "square.and.arrow.down") }
                    Button { editing = CharacterCard() } label: { Label("New character", systemImage: "plus") }
                } label: { Image(systemName: "plus.circle.fill") }
            }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [.png, .json, .data],
                          allowsMultipleSelection: true) { result in
                handleImport(result)
            }
            .sheet(item: $editing) { card in
                CharacterEditorView(card: card).environmentObject(store)
            }
            .alert("Import failed", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(importError ?? "") }
            .confirmationDialog("Delete \(pendingDelete?.name ?? "")?", isPresented: Binding(
                get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
                Button("Delete character and chat", role: .destructive) {
                    if let c = pendingDelete { store.delete(c.id) }
                    pendingDelete = nil
                }
            }
        }
    }

    private func row(_ card: CharacterCard) -> some View {
        HStack(spacing: 12) {
            AvatarView(characterID: card.id, name: card.name, size: 52)
            VStack(alignment: .leading, spacing: 3) {
                Text(card.name).font(.headline)
                Text(preview(card))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 2)
    }

    private func preview(_ card: CharacterCard) -> String {
        let text = store.chats[card.id]?.messages.last?.text ?? card.firstMessage
        let clean = text.replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "{{user}}", with: store.settings.persona.name, options: .caseInsensitive)
            .replacingOccurrences(of: "{{char}}", with: card.name, options: .caseInsensitive)
        return clean.isEmpty ? (card.description.isEmpty ? "Say hi" : card.description) : clean
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let e): importError = e.localizedDescription
        case .success(let urls):
            var errors: [String] = []
            for url in urls {
                do {
                    let r = try CardImporter.importFile(at: url)
                    var card = r.card
                    card.presetID = nil
                    store.upsert(card)
                    if let png = r.avatarPNG { store.setAvatar(png, for: card.id) }
                } catch {
                    errors.append("\(url.lastPathComponent): \(error.localizedDescription)")
                }
            }
            if !errors.isEmpty { importError = errors.joined(separator: "\n\n") }
        }
    }
}
