import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

struct CharacterListView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var models: ModelManager
    /// Owned by RootView so Discover can open a chat and the tab bar can hide inside one.
    @Binding var path: [UUID]
    var openModels: () -> Void
    var openSettings: () -> Void = {}
    var lock: () -> Void = {}
    @ObservedObject private var updater = AppUpdater.shared

    @State private var showImporter = false
    @State private var editing: CharacterCard? = nil
    @State private var importError: String? = nil
    @State private var pendingDelete: CharacterCard? = nil
    @State private var pendingURLs: [URL] = []
    @State private var showPhotos = false
    @State private var photoItem: PhotosPickerItem? = nil
    @State private var search = ""
    @State private var showBrowser = false
    @State private var shareItem: ShareItem? = nil

    private var shownCharacters: [CharacterCard] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return store.sortedCharacters }
        return store.sortedCharacters.filter {
            $0.name.localizedCaseInsensitiveContains(q) || $0.tags.contains { $0.localizedCaseInsensitiveContains(q) }
        }
    }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                if models.url(for: store.settings.selectedModelFile) == nil && !store.settings.computer.enabled {
                    Section {
                        Button(action: openModels) {
                            Label("Pick or download a model first", systemImage: "exclamationmark.triangle.fill")
                                .foregroundStyle(Theme.scarlet)
                        }
                    }
                    .cardRow()
                } else {
                    Section { modelStrip }.cardRow()
                }
                if updater.updateAvailable, let latest = updater.latestBuild {
                    Section {
                        Button(action: openSettings) {
                            Label("Build \(latest) is out (you have \(updater.installedBuild)). Tap to update.",
                                  systemImage: "arrow.down.circle.fill")
                                .foregroundStyle(Theme.scarlet)
                        }
                    }
                    .cardRow()
                }
                ForEach(shownCharacters) { card in
                    NavigationLink(value: card.id) {
                        row(card)
                    }
                    .cardRow()
                    .swipeActions {
                        Button(role: .destructive) { pendingDelete = card } label: { Label("Delete", systemImage: "trash") }
                        Button { editing = card } label: { Label("Edit", systemImage: "pencil") }.tint(.gray)
                    }
                    .swipeActions(edge: .leading) {
                        Button { store.togglePin(card.id) } label: {
                            Label(card.pinned ? "Unpin" : "Pin", systemImage: card.pinned ? "pin.slash" : "pin")
                        }
                        .tint(Theme.scarlet)
                    }
                    .contextMenu {
                        Button { store.togglePin(card.id) } label: {
                            Label(card.pinned ? "Unpin" : "Pin to top", systemImage: card.pinned ? "pin.slash" : "pin")
                        }
                        Button { editing = card } label: { Label("Edit", systemImage: "pencil") }
                        Button { store.duplicate(card.id) } label: { Label("Duplicate", systemImage: "plus.square.on.square") }
                        Button {
                            shareItem = ShareItem.file(named: "\(card.name).json", data: CardImporter.exportJSON(card))
                        } label: { Label("Export card (JSON)", systemImage: "square.and.arrow.up") }
                        Button(role: .destructive) { pendingDelete = card } label: { Label("Delete", systemImage: "trash") }
                    }
                }
            }
            .listRowSpacing(10)
            .tabBarRoom()
            .overlay {
                if store.characters.isEmpty {
                    ContentUnavailableView {
                        Label("No characters yet", systemImage: "person.crop.circle.badge.plus")
                    } description: {
                        Text("Import a character card (PNG or JSON from Chub or SillyTavern), or make your own.")
                    } actions: {
                        Button("Browse characters") { showBrowser = true }.buttonStyle(.borderedProminent)
                        Button("Import card from Files") { showImporter = true }
                        Button("Import card from Photos") { showPhotos = true }
                        Button("Create character") { editing = CharacterCard() }
                    }
                } else if shownCharacters.isEmpty {
                    ContentUnavailableView.search(text: search)
                }
            }
            .spaceBackground()
            .glassNavBar()
            .navigationTitle("Chats")
            .searchable(text: $search, prompt: "Search characters")
            .fullScreenCover(isPresented: $showBrowser) {
                CharacterBrowserView(onOpenChat: { id in path = [id] }).environmentObject(store)
            }
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url]).presentationDetents([.medium, .large])
            }
            .navigationDestination(for: UUID.self) { id in
                ChatView(characterID: id, store: store, models: models)
            }
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    if !store.settings.unlockCode.isEmpty {
                        Button(action: lock) { Image(systemName: "lock.fill") }
                            .accessibilityLabel("Lock (back to calculator)")
                    }
                }
                ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button { showBrowser = true } label: { Label("Browse characters", systemImage: "safari") }
                    Button { showImporter = true } label: { Label("Import card from Files", systemImage: "folder") }
                    Button { showPhotos = true } label: { Label("Import card from Photos", systemImage: "photo") }
                    Button { editing = CharacterCard() } label: { Label("New character", systemImage: "plus") }
                } label: { Image(systemName: "plus") }
                    .accessibilityLabel("Add character")
                }
            }
            .sheet(isPresented: $showImporter, onDismiss: processPicked) {
                // asCopy: iOS copies the card into the app, so iCloud/Downloads files always open.
                DocumentPicker(types: [.png, .json, .image, .data], asCopy: true) { urls in
                    pendingURLs = urls
                    showImporter = false
                }
                .ignoresSafeArea()
            }
            .photosPicker(isPresented: $showPhotos, selection: $photoItem, matching: .images)
            .onChange(of: photoItem) { _, item in
                guard let item else { return }
                photoItem = nil
                Task {
                    guard let data = try? await item.loadTransferable(type: Data.self) else {
                        importError = "Couldn't read that photo."
                        return
                    }
                    let job: () throws -> CardImporter.Result = { try CardImporter.importData(data) }
                    importCards([("Photo", job)])
                }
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

    /// Which model is answering, and how fast the last reply was on the PC.
    private var modelStrip: some View {
        // The PC connection isn't observable, so look again every couple of seconds.
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let pc = store.settings.computer.enabled
            let remote = RemoteEngine.shared
            let online = !pc || remote.reachable
            let file = pc ? remote.currentModel : store.settings.selectedModelFile ?? ""
            let name = ModelManager.suggestions.first { ComputerControl.base($0.file) == ComputerControl.base(file) }?.title
                ?? file.replacingOccurrences(of: ".gguf", with: "")
            HStack(spacing: 10) {
                Circle().fill(online ? Color.green : Color.orange).frame(width: 8, height: 8)
                VStack(alignment: .leading, spacing: 2) {
                    Text(online ? name : "Your PC isn't connected")
                        .font(store.settings.appFont.font(.footnote, bold: true)).lineLimit(1)
                    Text(pc ? "On your PC" : "On this iPhone").font(.caption2).foregroundStyle(.secondary)
                }
                Spacer()
                if pc, online, remote.lastSpeed > 0 {
                    Text(String(format: "%.0f tok/s", remote.lastSpeed)).font(.footnote).foregroundStyle(.secondary)
                }
            }
            .accessibilityElement(children: .combine)
        }
    }

    private func row(_ card: CharacterCard) -> some View {
        HStack(spacing: 14) {
            AvatarView(characterID: card.id, name: card.name, size: 52)
                .overlay(Circle().stroke(Theme.accentGradient, lineWidth: 1.5))
                .shadow(color: Theme.scarlet.opacity(0.28), radius: 12)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 4) {
                    Text(card.name).font(store.settings.appFont.font(.headline))
                    if card.pinned {
                        Image(systemName: "pin.fill").font(.caption2).foregroundStyle(Theme.scarlet)
                    }
                }
                Text(preview(card))
                    .font(store.settings.appFont.font(.subheadline))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .padding(.vertical, 6)
    }

    private func preview(_ card: CharacterCard) -> String {
        let text = store.chats[card.id]?.messages.last?.text ?? card.firstMessage
        let clean = text.replacingOccurrences(of: "*", with: "")
            .replacingOccurrences(of: "{{user}}", with: store.settings.persona.name, options: .caseInsensitive)
            .replacingOccurrences(of: "{{char}}", with: card.name, options: .caseInsensitive)
        return clean.isEmpty ? (card.description.isEmpty ? "Say hi" : card.description) : clean
    }

    private func processPicked() {
        let urls = pendingURLs
        pendingURLs = []
        guard !urls.isEmpty else { return }
        let jobs: [(String, () throws -> CardImporter.Result)] = urls.map { url in
            (url.lastPathComponent, { try CardImporter.importFile(at: url) })
        }
        importCards(jobs)
    }

    /// Imports cards, then opens the chat if exactly one was added.
    private func importCards(_ jobs: [(String, () throws -> CardImporter.Result)]) {
        var errors: [String] = []
        var added: [UUID] = []
        for (name, job) in jobs {
            do {
                added.append(store.addImported(try job()))
            } catch {
                errors.append(jobs.count > 1 ? "\(name): \(error.localizedDescription)" : error.localizedDescription)
            }
        }
        if !errors.isEmpty {
            importError = errors.joined(separator: "\n\n")
        } else if added.count == 1 {
            path = [added[0]]
        }
    }
}
