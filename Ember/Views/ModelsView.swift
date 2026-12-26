import SwiftUI
import UniformTypeIdentifiers

struct ModelsView: View {
    @Environment(DataStore.self) private var store
    @Environment(ModelManager.self) private var models
    @State private var showImporter = false
    @State private var customURL = ""
    @State private var importError: String? = nil
    @State private var pendingDelete: ModelFile? = nil
    @State private var pickedModel: URL? = nil

    private var ramGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }

    var body: some View {
        NavigationStack {
            CardPage(title: "Models") {
                CardGroup(title: "On this iPhone", footer: "Tap a model to use it. This phone has about \(Int(ramGB.rounded())) GB of memory: 8B models (~5 GB) are safe, 12B (~7 GB) is the most that fits.") {
                    if models.files.isEmpty {
                        Text("No models yet. Download one below, or import a .gguf from the Files app.")
                            .foregroundStyle(.secondary)
                            .cardRowPadding()
                        CardDivider()
                    }
                    ForEach(models.files) { f in
                        HStack(spacing: 12) {
                            Button { select(f.name) } label: {
                                HStack(spacing: 12) {
                                    CheckMark(on: store.settings.selectedModelFile == f.name)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(f.name).fontWeight(.semibold).lineLimit(2).multilineTextAlignment(.leading)
                                        Text(f.size.gbString).font(.footnote).foregroundStyle(.secondary)
                                    }
                                    Spacer(minLength: 0)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityAddTraits(store.settings.selectedModelFile == f.name ? .isSelected : [])
                            Button { pendingDelete = f } label: {
                                Image(systemName: "trash").foregroundStyle(.secondary).frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .padding(.trailing, -12)
                            .accessibilityLabel("Delete \(f.name)")
                        }
                        .cardRowPadding()
                        CardDivider()
                    }
                    Button { showImporter = true } label: {
                        Label(models.importing ? "Copying…" : "Import .gguf from Files", systemImage: "folder")
                    }
                    .disabled(models.importing)
                    .buttonStyle(CardRowButton())
                }

                if let name = models.downloadName {
                    CardGroup(title: "Downloading") {
                        VStack(alignment: .leading, spacing: 10) {
                            Metric(value: "\(Int((models.downloadProgress ?? 0) * 100))", unit: "%", size: 44)
                            ProgressView(value: models.downloadProgress ?? 0)
                            Text(name).font(.subheadline).lineLimit(1)
                            Text("You can leave the app, it keeps downloading.").font(.footnote).foregroundStyle(.secondary)
                        }
                        .cardRowPadding()
                        CardDivider()
                        Button("Cancel download", role: .destructive) { models.cancelDownload() }.buttonStyle(CardRowButton())
                    }
                }
                if let err = models.downloadError {
                    CardGroup { Text(err).foregroundStyle(Theme.scarlet).font(.footnote).cardRowPadding() }
                }

                CardGroup(title: "Uncensored roleplay models", footer: "Installing a model switches to it and sets up Chai-style replies: short, casual and in character.") {
                    let phoneModels = ModelManager.suggestions.filter { !$0.pcOnly }
                    ForEach(Array(phoneModels.enumerated()), id: \.element.id) { index, s in
                        if index > 0 { CardDivider() }
                        let have = models.files.contains { $0.name == s.file }
                        HStack(spacing: 14) {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(s.title).fontWeight(.semibold)
                                Text("\(s.note) · \(String(format: "%.1f", s.sizeGB))\u{00A0}GB")
                                    .font(.footnote).foregroundStyle(.secondary)
                            }
                            Spacer(minLength: 0)
                            if have {
                                Image(systemName: "checkmark").fontWeight(.semibold).foregroundStyle(.secondary).accessibilityLabel("Installed")
                            } else {
                                Button("Install") { models.download(urlString: s.url) }
                                    .buttonStyle(PillButton(main: false))
                                    .fixedSize()
                                    .disabled(models.downloadName != nil)
                                    .accessibilityLabel("Install \(s.title)")
                            }
                        }
                        .cardRowPadding()
                    }
                }

                CardGroup(title: "Download from a link", footer: "On Hugging Face, open Files and versions, long-press the download arrow next to the .gguf file, and copy the link.") {
                    // Verbatim, or the example shows up as a blue link.
                    TextField("Model link", text: $customURL, prompt: Text(verbatim: "https://huggingface.co/…/model.gguf"))
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                        .accessibilityLabel("Model link")
                        .padding(.horizontal, 18)
                        .frame(minHeight: 50)
                        .background(Theme.surface, in: Capsule())
                    Button {
                        models.download(urlString: customURL)
                        if models.downloadError == nil { customURL = "" } // a mistyped link stays, ready to fix
                    } label: { Label("Download", systemImage: "arrow.down.to.line") }
                    .disabled(customURL.isEmpty || models.downloadName != nil)
                    .buttonStyle(PillButton(wide: true))
                    .padding(.vertical, 12)
                }

                Button("Unload model from memory") {
                    Task { await ChatController.unloadModel() }
                }
                .buttonStyle(PillButton(main: false, wide: true))
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationTitle("Models")
            .refreshable { models.refresh() }
            .sheet(isPresented: $showImporter, onDismiss: importPicked) {
                // asCopy false: models are huge, so read them in place and copy once.
                DocumentPicker(types: [UTType(filenameExtension: "gguf") ?? .data, .data], asCopy: false) { urls in
                    pickedModel = urls.first
                    showImporter = false
                }
                .ignoresSafeArea()
            }
            .alert("Couldn't import", isPresented: Binding(get: { importError != nil }, set: { if !$0 { importError = nil } })) {
                Button("OK", role: .cancel) {}
            } message: { Text(importError ?? "") }
            .confirmationDialog("Delete \(pendingDelete?.name ?? "")?", isPresented: Binding(
                get: { pendingDelete != nil }, set: { if !$0 { pendingDelete = nil } }), titleVisibility: .visible) {
                Button("Delete file", role: .destructive) {
                    if let f = pendingDelete {
                        if store.settings.selectedModelFile == f.name {
                            store.settings.selectedModelFile = nil
                            Task { await ChatController.unloadModel() }
                        }
                        models.delete(f)
                    }
                    pendingDelete = nil
                }
            }
            .onChange(of: models.files) { _, files in
                if store.settings.selectedModelFile == nil, let first = files.first {
                    select(first.name)
                }
            }

        }
    }

    /// Uses a model and sets the chat template that matches it, so no template junk leaks into replies.
    private func select(_ name: String) {
        models.useModel(name, store: store, freshInstall: false)
    }

    private func importPicked() {
        guard let url = pickedModel else { return }
        pickedModel = nil
        guard url.pathExtension.lowercased() == "gguf" else {
            importError = "That isn't a .gguf model file."
            return
        }
        Task {
            do {
                try await models.importFile(url)
                select(url.lastPathComponent)
            } catch { importError = error.localizedDescription }
        }
    }
}
