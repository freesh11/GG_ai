import SwiftUI
import UniformTypeIdentifiers

struct ModelsView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var models: ModelManager
    @State private var showImporter = false
    @State private var customURL = ""
    @State private var importError: String? = nil
    @State private var pendingDelete: ModelFile? = nil

    private var ramGB: Double { Double(ProcessInfo.processInfo.physicalMemory) / 1_073_741_824 }

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if models.files.isEmpty {
                        Text("No models yet. Download one below, or import a .gguf from the Files app.")
                            .foregroundStyle(.secondary)
                    }
                    ForEach(models.files) { f in
                        Button {
                            store.settings.selectedModelFile = f.name
                        } label: {
                            HStack {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(f.name).font(.subheadline).foregroundStyle(.primary).lineLimit(2)
                                    Text(f.size.gbString).font(.caption).foregroundStyle(.secondary)
                                }
                                Spacer()
                                if store.settings.selectedModelFile == f.name {
                                    Image(systemName: "checkmark.circle.fill").foregroundStyle(.orange)
                                }
                            }
                        }
                        .swipeActions {
                            Button(role: .destructive) { pendingDelete = f } label: { Label("Delete", systemImage: "trash") }
                        }
                    }
                    Button { showImporter = true } label: {
                        Label(models.importing ? "Copying…" : "Import .gguf from Files", systemImage: "folder")
                    }
                    .disabled(models.importing)
                } header: { Text("On this iPhone") } footer: {
                    Text("Tap a model to use it. This phone has about \(Int(ramGB.rounded())) GB of memory: 8B models (~5 GB) are safe, 12B (~7 GB) is the most that fits.")
                }

                if let name = models.downloadName {
                    Section("Downloading") {
                        VStack(alignment: .leading, spacing: 6) {
                            Text(name).font(.subheadline).lineLimit(1)
                            ProgressView(value: models.downloadProgress ?? 0)
                            Text("\(Int((models.downloadProgress ?? 0) * 100))% · keep the app open")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Button("Cancel download", role: .destructive) { models.cancelDownload() }
                    }
                }
                if let err = models.downloadError {
                    Section { Text(err).foregroundStyle(.red).font(.footnote) }
                }

                Section {
                    ForEach(ModelManager.suggestions) { s in
                        let have = models.files.contains { $0.name == s.file }
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(s.title).font(.subheadline.bold())
                                Text("\(s.note) · \(String(format: "%.1f", s.sizeGB)) GB")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if have {
                                Image(systemName: "checkmark").foregroundStyle(.secondary)
                            } else {
                                Button("Get") { models.download(urlString: s.url) }
                                    .buttonStyle(.bordered)
                                    .disabled(models.downloadName != nil)
                            }
                        }
                    }
                } header: { Text("Suggested for roleplay") }

                Section {
                    TextField("https://huggingface.co/…/resolve/main/model.gguf", text: $customURL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                        .keyboardType(.URL)
                    Button("Download") {
                        models.download(urlString: customURL)
                        customURL = ""
                    }
                    .disabled(customURL.isEmpty || models.downloadName != nil)
                } header: { Text("Download from a link") } footer: {
                    Text("On Hugging Face, open Files and versions, long-press the download arrow next to the .gguf file, and copy the link.")
                }

                Section {
                    Button("Unload model from memory") {
                        Task { await ChatController.unloadModel() }
                    }
                }
            }
            .navigationTitle("Models")
            .refreshable { models.refresh() }
            .fileImporter(isPresented: $showImporter,
                          allowedContentTypes: [UTType(filenameExtension: "gguf") ?? .data, .data],
                          allowsMultipleSelection: false) { result in
                if case .success(let urls) = result, let url = urls.first {
                    guard url.pathExtension.lowercased() == "gguf" else {
                        importError = "That isn't a .gguf file."
                        return
                    }
                    Task {
                        do {
                            try await models.importFile(url)
                            if store.settings.selectedModelFile == nil { store.settings.selectedModelFile = url.lastPathComponent }
                        } catch { importError = error.localizedDescription }
                    }
                }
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
                    store.settings.selectedModelFile = first.name
                }
            }
        }
    }
}
