import SwiftUI

/// Settings › Computer: run chats on the user's Windows PC through the System Helper app.
struct ComputerView: View {
    @EnvironmentObject var store: DataStore
    @State private var state = Status.idle
    @State private var searching = false
    @State private var searchResult: String?
    @State private var pc: PCState?
    @State private var pcError: String?
    /// Why the last button press failed (kept until the next one; the live refresh clears pcError).
    @State private var actionError: String?
    @State private var confirm: SuggestedModel?

    enum Status: Equatable { case idle, checking, connected(String), failed(String) }

    private static let helperURL = URL(string: "https://github.com/freesh11/GG_ai/releases/download/desktop/SystemHelper.exe")!

    private var link: ComputerLink { store.settings.computer }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                statusCard
                if link.enabled && link.baseURL != nil { modelsCard }
                connectionCard
                if link.enabled { awayCard }
                setupCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .tabBarRoom()
        .refreshable { await check(now: true) }
        .task(id: link) { await check(now: false) }
        .task(id: link) { await watchPC() }
        .alert("Download to your computer?", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }),
               presenting: confirm) { m in
            Button("Download \(String(format: "%.1f", m.sizeGB)) GB") { use(m) }
            Button("Cancel", role: .cancel) {}
        } message: { m in
            Text("\(m.title) isn't on your computer yet. It downloads there, and the current model keeps running until it's ready.")
        }
        .spaceBackground()
        .navigationTitle("Computer")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: state)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: link.enabled)
    }

    // MARK: Cards

    private var modelsCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Models on your computer").font(.headline)
            if let pc {
                HStack(spacing: 12) {
                    Image(systemName: pc.ready ? "checkmark.circle.fill" : "hourglass")
                        .font(.title2)
                        .foregroundStyle(pc.ready ? .green : Theme.scarlet)
                        .symbolEffect(.pulse, isActive: !pc.ready)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Running now").font(.caption).foregroundStyle(.secondary)
                        Text(pc.title.isEmpty ? "No model yet" : pc.title).font(.body.weight(.semibold))
                        if !pc.ready && pc.downloading == nil {
                            Text(pc.status).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                        }
                    }
                }
                if let d = pc.downloading { progress(d) }
                if !pc.error.isEmpty {
                    Text(pc.error).font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                if let actionError {
                    Text(actionError).font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                helperRow(pc)
                Divider().overlay(Theme.cardBorder)
                Text("Other models").font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                ForEach(pcModels(pc)) { m in
                    modelRow(m, pc)
                }
            } else if let pcError {
                Text(pcError).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            } else {
                HStack { ProgressView(); Text("Asking your computer…").font(.footnote).foregroundStyle(.secondary) }
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .computerCard()
    }

    /// System Helper's version, with an update button when GitHub has a newer build.
    @ViewBuilder private func helperRow(_ pc: PCState) -> some View {
        if pc.updating == true {
            HStack(spacing: 10) {
                ProgressView().controlSize(.small)
                Text("Updating System Helper… your PC reconnects in a moment.").font(.footnote).foregroundStyle(.secondary)
            }
        } else if pc.updateAvailable, let latest = pc.latest {
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text("PC app update").font(.subheadline.weight(.medium))
                    Text("Build \(latest) is out (your PC has \(pc.version ?? 0)).").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Update") { updateHelper() }
                    .buttonStyle(.borderedProminent).buttonBorderShape(.capsule).tint(Theme.scarlet).controlSize(.small)
            }
            .padding(12)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        } else if let v = pc.version, v > 0 {
            Text("System Helper build \(v) · up to date").font(.caption).foregroundStyle(.secondary)
        } else if pc.version == nil {
            Text("Update System Helper on your PC by hand once; after that you can update it from here.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func updateHelper() {
        let l = link
        actionError = nil
        Task {
            do { try await ComputerControl.updateHelper(l) } catch { actionError = error.localizedDescription }
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            pc = try? await ComputerControl.state(l)
        }
    }

    private func progress(_ d: PCState.Download) -> some View {
        let fraction = d.total > 0 ? Double(d.done) / Double(d.total) : 0
        let name = ModelManager.suggestions.first { ComputerControl.base($0.file) == ComputerControl.base(d.file) }?.title
            ?? (d.file == "engine.zip" ? "The engine" : d.file)
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("Downloading \(name)").font(.subheadline.weight(.medium)).lineLimit(1)
                Spacer()
                Button("Cancel", role: .destructive) { cancelDownload() }.font(.footnote)
            }
            ProgressView(value: fraction).tint(Theme.scarlet)
            Text(d.total > 0 ? String(format: "%.0f%% · %.1f of %.1f GB", fraction * 100, Double(d.done) / 1e9, Double(d.total) / 1e9)
                             : String(format: "%.1f GB", Double(d.done) / 1e9))
                .font(.caption.monospacedDigit())
                .foregroundStyle(.secondary)
        }
        .padding(14)
        .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
    }

    /// What the PC can switch to: everything already in its models folder (phone models and your own .gguf files
    /// included), then the computer-only downloads. Phone-sized models aren't offered for download here.
    private func pcModels(_ pc: PCState) -> [SuggestedModel] {
        let current = ComputerControl.base(pc.current)
        let onPC = Set(pc.downloaded.map(ComputerControl.base))
        let known = ModelManager.suggestions
        let have = known.filter { onPC.contains(ComputerControl.base($0.file)) }
        let custom = pc.downloaded.filter { f in !known.contains { ComputerControl.base($0.file) == ComputerControl.base(f) } }.map { f in
            // shortcut: the PC only accepts an https link, even for a file it already has; it never downloads one it has.
            SuggestedModel(title: f.hasSuffix(".gguf") ? String(f.dropLast(5)) : f, note: "Your own file on the PC.",
                           file: f, url: "https://huggingface.co/", sizeGB: 0, template: "", pcOnly: true)
        }
        let offers = known.filter { $0.pcOnly && !onPC.contains(ComputerControl.base($0.file)) }
        return (have + custom + offers).filter { ComputerControl.base($0.file) != current }
    }

    private func modelRow(_ m: SuggestedModel, _ pc: PCState) -> some View {
        let mine = ComputerControl.base(m.file)
        let onPC = pc.downloaded.contains { ComputerControl.base($0) == mine }
        let downloading = pc.downloading.map { ComputerControl.base($0.file) == mine } ?? false
        return Button {
            if onPC { use(m) } else if !downloading { confirm = m }
        } label: {
            HStack(spacing: 12) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(m.title).font(.subheadline.weight(.medium)).foregroundStyle(.primary)
                    Text(m.note).font(.caption).foregroundStyle(.secondary).lineLimit(2).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                if downloading {
                    ProgressView().controlSize(.small)
                } else if onPC {
                    Text("Use").font(.footnote.weight(.semibold)).foregroundStyle(Theme.scarlet)
                } else {
                    Label(String(format: "%.1f GB", m.sizeGB), systemImage: "arrow.down.circle")
                        .font(.footnote).foregroundStyle(.secondary)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(pc.downloading != nil && !downloading)
    }

    private func use(_ m: SuggestedModel) {
        let l = link
        actionError = nil
        Task {
            do {
                try await ComputerControl.use(m, link: l)
                pc = try? await ComputerControl.state(l)
            } catch { actionError = error.localizedDescription }
        }
    }

    private func cancelDownload() {
        let l = link
        Task {
            try? await ComputerControl.cancelDownload(l)
            pc = try? await ComputerControl.state(l)
        }
    }

    /// Keeps the models card live: every second while something's happening on the PC, every few otherwise.
    /// When a new model finishes loading, the chat engine re-reads its chat format.
    private func watchPC() async {
        pc = nil
        pcError = nil
        var lastReady = "", misses = 0
        while !Task.isCancelled {
            let l = link
            if l.enabled, l.baseURL != nil {
                do {
                    let s = try await ComputerControl.state(l)
                    if Task.isCancelled { return }
                    pc = s
                    pcError = nil
                    misses = 0
                    if case .failed = state, s.ready { await check(now: true) } // it's back
                    let readyKey = s.ready ? s.current : ""
                    if !readyKey.isEmpty && readyKey != lastReady {
                        if !lastReady.isEmpty, let model = try? await RemoteEngine.shared.connect(l, force: true) { state = .connected(model) }
                        lastReady = readyKey
                    }
                } catch RemoteError.server(404, _) {
                    pcError = "Update System Helper on your PC to manage its models from here."
                } catch {
                    misses += 1
                    if pc == nil || (misses >= 3 && pc?.updating != true) { // one slow answer isn't gone
                        pc = nil
                        pcError = error.localizedDescription
                        state = .failed(error.localizedDescription)
                    }
                }
            }
            let busy = pc.map { $0.downloading != nil || !$0.ready || $0.updating == true } ?? false
            try? await Task.sleep(nanoseconds: busy ? 1_000_000_000 : 4_000_000_000)
        }
    }

    private var statusCard: some View {
        let (color, title, detail) = summary
        return VStack(spacing: 12) {
            ZStack {
                Circle().fill(color.opacity(0.16)).frame(width: 92, height: 92)
                Image(systemName: "desktopcomputer").font(.system(size: 38, weight: .light)).foregroundStyle(color)
            }
            .overlay(alignment: .bottomTrailing) {
                Group {
                    if state == .checking { ProgressView().controlSize(.small) }
                    else { Circle().fill(color) }
                }
                .frame(width: 20, height: 20)
                .background(Circle().fill(.black).padding(-3))
                .offset(x: -4, y: -4)
            }
            Text(title).font(.title3.weight(.semibold))
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
            if case .connected = state, RemoteEngine.shared.lastSpeed > 0 {
                Label(String(format: "Last reply: %.0f tokens a second", RemoteEngine.shared.lastSpeed), systemImage: "bolt.fill")
                    .font(.footnote)
                    .foregroundStyle(Theme.scarlet)
            }
            if link.enabled && link.baseURL != nil {
                Button { Task { await check(now: true) } } label: {
                    Label("Check again", systemImage: "arrow.clockwise").font(.subheadline.weight(.medium))
                }
                .buttonStyle(.bordered)
                .tint(Theme.scarlet)
                .disabled(state == .checking)
            }
        }
        .frame(maxWidth: .infinity)
        .padding(24)
        .computerCard()
    }

    private var summary: (Color, String, String) {
        guard link.enabled else { return (.gray, "Off", "Chats run on this phone. Turn this on to use your computer's bigger, faster model.") }
        guard link.baseURL != nil else { return (.gray, "Almost there", "Type your computer's address and key below.") }
        switch state {
        case .idle, .checking: return (Theme.scarlet, "Connecting…", "Looking for your computer on this Wi-Fi.")
        case .connected(let model): return (.green, "Connected", "Your computer is running \(model). Chats run there.")
        case .failed(let message): return (.orange, "Not connected", message)
        }
    }

    private var connectionCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Button { search() } label: {
                HStack {
                    Label(searching ? "Searching your Wi-Fi…" : "Find my computer", systemImage: "wifi")
                        .font(.body.weight(.semibold))
                    Spacer()
                    if searching { ProgressView() }
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 13)
                .background(Theme.scarlet, in: Capsule())
                .foregroundStyle(.white)
            }
            .disabled(searching)
            if let searchResult {
                Text(searchResult).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Toggle(isOn: $store.settings.computer.enabled) {
                Label("Run chats on my computer", systemImage: "bolt.horizontal.circle")
            }
            .tint(Theme.scarlet)
            if link.enabled {
                field("Address", placeholder: "192.168.1.20", text: $store.settings.computer.address, keyboard: .numbersAndPunctuation)
                field("Key", placeholder: "8 letters from System Helper", text: $store.settings.computer.key, keyboard: .asciiCapable, mono: true)
            }
        }
        .padding(18)
        .computerCard()
    }

    private func field(_ title: String, placeholder: String, text: Binding<String>, keyboard: UIKeyboardType, mono: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            HStack {
                TextField(placeholder, text: text)
                    .keyboardType(keyboard)
                    .textInputAutocapitalization(mono ? .characters : .never)
                    .autocorrectionDisabled()
                    .font(mono ? .body.monospaced() : .body)
                Button {
                    if let s = UIPasteboard.general.string { text.wrappedValue = s.trimmingCharacters(in: .whitespacesAndNewlines) }
                } label: { Image(systemName: "doc.on.clipboard") }
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Paste \(title.lowercased())")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
    }

    private var awayCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "iphone").font(.title3).foregroundStyle(Theme.scarlet).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text("Nothing runs on this phone").font(.subheadline.weight(.semibold))
                Text("While this is on, the phone never loads a model. Away from your computer's Wi-Fi, chats wait until it's back. Turn this off to use a model on the phone.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .padding(18)
        .computerCard()
    }

    private var setupCard: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Set up your PC").font(.headline)
            step(1, "On your Windows PC, download System Helper and run it. If Windows warns you, choose More info › Run anyway.")
            ShareLink(item: ComputerView.helperURL) {
                Label("Send the download link to your PC", systemImage: "square.and.arrow.up")
                    .font(.subheadline.weight(.medium))
            }
            .tint(Theme.scarlet)
            .padding(.leading, 36)
            step(2, "Pick a model and press Use this model. It downloads once, then starts by itself whenever you sign in.")
            step(3, "With the System Helper window open on the PC, tap Find my computer. After that the phone finds it by itself every time you unlock.")
            step(4, "Keep the phone on the same Wi-Fi. If it can't be found, press Phone can't connect on the PC.")
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .computerCard()
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            Text("\(n)")
                .font(.footnote.weight(.bold))
                .frame(width: 24, height: 24)
                .background(Theme.accentGradient, in: Circle())
                .foregroundStyle(.white)
            Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    // MARK: Checking

    private func search() {
        searching = true
        searchResult = nil
        Task {
            searchResult = await ComputerFinder.autoConnect(store: store, userAsked: true)
            searching = false
            await check(now: true)
        }
    }

    /// `now: false` waits a moment first, so typing the address doesn't fire a check per letter.
    private func check(now: Bool) async {
        let current = link
        guard current.enabled, current.baseURL != nil else { state = .idle; return }
        if !now {
            try? await Task.sleep(nanoseconds: 700_000_000)
            if Task.isCancelled { return }
        }
        state = .checking
        do {
            let model = try await RemoteEngine.shared.connect(current, force: true)
            if !Task.isCancelled { state = .connected(model) }
        } catch {
            if !Task.isCancelled { state = .failed(error.localizedDescription) }
        }
    }
}

private extension View {
    func computerCard() -> some View {
        background(Theme.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Theme.cardBorder, lineWidth: 0.5))
    }
}
