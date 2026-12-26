import SwiftUI
import UniformTypeIdentifiers
import PhotosUI

struct CharacterListView: View {
    @Environment(DataStore.self) private var store
    @Environment(ModelManager.self) private var models
    @Environment(\.appFont) private var font
    /// Owned by RootView so Discover can open a chat and the tab bar can hide inside one.
    @Binding var path: [UUID]
    var openModels: () -> Void
    var openSettings: () -> Void = {}
    var lock: () -> Void = {}
    private let updater = AppUpdater.shared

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
            let _ = Probe.hit("List")
            let shown = shownCharacters
            List {
                Group {
                    header
                    if models.url(for: store.settings.selectedModelFile) == nil && !store.settings.computer.enabled {
                        Button(action: openModels) {
                            Label("Pick or download a model first", systemImage: "exclamationmark.triangle.fill")
                        }
                        .buttonStyle(CardRowButton())
                    } else {
                        ModelStrip()
                    }
                    if updater.updateAvailable, let latest = updater.latestBuild {
                        Button(action: openSettings) {
                            Label("Build \(latest) is out (you have \(updater.installedBuild)). Tap to update.",
                                  systemImage: "arrow.down.circle.fill")
                        }
                        .buttonStyle(CardRowButton())
                    }
                    if store.characters.isEmpty { emptyState } else { searchField }
                }
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 8, leading: 20, bottom: 8, trailing: 20))
                .listRowBackground(Color.clear)
                ForEach(shown) { card in
                    Button { path = [card.id] } label: { row(card) }
                    .buttonStyle(RowPress())
                    .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                    .listRowBackground(Color.clear)
                    .listRowSeparatorTint(Theme.line)
                    .listRowSeparator(card.id == shown.first?.id ? .hidden : .visible, edges: .top)
                    .listRowSeparator(card.id == shown.last?.id ? .hidden : .visible, edges: .bottom)
                    .alignmentGuide(.listRowSeparatorLeading) { _ in 0 }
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
                if shown.isEmpty && !store.characters.isEmpty {
                    ContentUnavailableView.search(text: search)
                        .listRowSeparator(.hidden)
                        .listRowBackground(Color.clear)
                }
            }
            .listStyle(.plain)
            .scrollDismissesKeyboard(.interactively)
            .tabBarRoom()
            .pageBackground()
            .statusBarCover()
            .toolbar(.hidden, for: .navigationBar)
            .navigationTitle("Chats")
            .fullScreenCover(isPresented: $showBrowser) {
                CharacterBrowserView(onOpenChat: { id in path = [id] }).environment(store)
            }
            .sheet(item: $shareItem) { item in
                ShareSheet(items: [item.url]).presentationDetents([.medium, .large])
            }
            .navigationDestination(for: UUID.self) { id in
                ChatView(characterID: id, store: store, models: models)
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
                CharacterEditorView(card: card).environment(store)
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

    private var header: some View {
        HStack(spacing: 8) {
            PageTitle(title: "Chats")
            Spacer()
            if !store.settings.unlockCode.isEmpty {
                Button(action: lock) { RoundIcon(icon: "lock.fill") }
                    .accessibilityLabel("Lock (back to calculator)")
            }
            Menu {
                Button { showBrowser = true } label: { Label("Browse characters", systemImage: "safari") }
                Button { showImporter = true } label: { Label("Import card from Files", systemImage: "folder") }
                Button { showPhotos = true } label: { Label("Import card from Photos", systemImage: "photo") }
                Button { editing = CharacterCard() } label: { Label("New character", systemImage: "plus") }
            } label: { RoundIcon(icon: "plus", main: true) }
                .accessibilityLabel("Add character")
        }
        .buttonStyle(.plain) // several buttons in one list row: each only answers its own tap
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("Search characters", text: $search)
                .autocorrectionDisabled()
                .submitLabel(.search)
            if !search.isEmpty {
                Button { search = "" } label: {
                    Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.leading, 16)
        .padding(.trailing, search.isEmpty ? 16 : 2)
        .frame(minHeight: 46)
        .background(Theme.surface, in: Capsule())
    }

    private var emptyState: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.crop.circle.badge.plus").font(.system(size: 44)).foregroundStyle(.secondary)
            Text("No characters yet").font(font.display(.title3))
            Text("Import a character card (PNG or JSON from Chub or SillyTavern), or make your own.")
                .font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Browse characters") { showBrowser = true }.buttonStyle(PillButton(wide: true))
            Button("Import card from Files") { showImporter = true }.buttonStyle(PillButton(main: false, wide: true))
            Button("Import card from Photos") { showPhotos = true }.buttonStyle(PillButton(main: false, wide: true))
            Button("Create character") { editing = CharacterCard() }.buttonStyle(PillButton(main: false, wide: true))
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
    }

    private func row(_ card: CharacterCard) -> some View {
        HStack(spacing: 14) {
            AvatarView(characterID: card.id, name: card.name, size: 58)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    Text(card.name).font(font.font(.headline)).lineLimit(1)
                    if card.pinned {
                        Image(systemName: "pin.fill").font(.caption).foregroundStyle(Theme.scarlet).accessibilityLabel("Pinned")
                    }
                }
                Text(preview(card))
                    .font(font.font(.subheadline))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                    .multilineTextAlignment(.leading)
            }
            Spacer(minLength: 0)
        }
        .padding(.vertical, 13)
        .contentShape(Rectangle())
    }

    private func preview(_ card: CharacterCard) -> String {
        let text = store.chats[card.id]?.messages.last?.text ?? card.firstMessage
        let clean = text.prefix(300).replacingOccurrences(of: "*", with: "")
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

private struct RowPress: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// How fast the last reply was, and which model is answering.
private struct ModelStrip: View {
    @Environment(DataStore.self) private var store

    var body: some View {
        // The PC connection can't announce changes, so look again every couple of seconds.
        TimelineView(.periodic(from: .now, by: 2)) { _ in
            let pc = store.settings.computer.enabled
            let remote = RemoteEngine.shared
            let online = !pc || remote.reachable
            let file = pc ? remote.currentModel : store.settings.selectedModelFile ?? ""
            let name = ModelManager.suggestions.first { ComputerControl.base($0.file) == ComputerControl.base(file) }?.title
                ?? file.replacingOccurrences(of: ".gguf", with: "")
            let speed = pc && online ? remote.lastSpeed : 0
            HStack(alignment: .bottom, spacing: 16) {
                if speed > 0 {
                    Metric(value: String(format: "%.0f", speed), unit: "tok/s")
                    Spacer(minLength: 0)
                }
                VStack(alignment: speed > 0 ? .trailing : .leading, spacing: 3) {
                    Text(online ? name : "PC not connected").font(.subheadline.weight(.bold)).lineLimit(2)
                        .multilineTextAlignment(speed > 0 ? .trailing : .leading)
                    HStack(spacing: 6) {
                        Circle().fill(online ? Theme.good : Color.orange).frame(width: 8, height: 8)
                        Text(pc ? "on your PC" : "on this iPhone").font(.footnote).foregroundStyle(.secondary)
                    }
                }
                .padding(.bottom, speed > 0 ? 8 : 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)
        }
    }
}
