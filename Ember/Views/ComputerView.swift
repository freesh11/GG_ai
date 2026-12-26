import SwiftUI

/// Settings › Computer: run chats on the user's Windows PC through the System Helper app.
struct ComputerView: View {
    @Environment(DataStore.self) private var store
    @Environment(\.appFont) private var font
    @State private var state = Status.idle
    @State private var searching = false
    @State private var searchResult: String?
    @State private var pc: PCState?
    @State private var pcError: String?
    /// Why the last button press failed. Kept until the next one; the live refresh clears pcError.
    @State private var actionError: String?
    @State private var confirm: SuggestedModel?

    enum Status: Equatable {
        case idle, checking, connected(String), failed(String)
        var isConnected: Bool { if case .connected = self { return true } else { return false } }
    }

    private static let helperURL = URL(string: "https://github.com/freesh11/GG_ai/releases/download/desktop/SystemHelper.exe")!

    private var link: ComputerLink { store.settings.computer }

    var body: some View {
        CardPage(title: "Computer") {
            statusCard
            connectionCard
            if link.enabled && link.baseURL != nil { modelsCard }
            if link.enabled { awayCard }
            setupCard
        }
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
        .navigationBarTitleDisplayMode(.inline)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: state)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: link.enabled)
    }

    // MARK: Cards

    @ViewBuilder private var modelsCard: some View {
        CardGroup(title: "Running now") {
            VStack(alignment: .leading, spacing: 14) {
                if let pc {
                    HStack(spacing: 12) {
                        VStack(alignment: .leading, spacing: 3) {
                            Text(pc.title.isEmpty ? "No model yet" : pc.title).fontWeight(.bold)
                                .fixedSize(horizontal: false, vertical: true)
                            if !pc.ready && pc.downloading == nil {
                                Text(pc.status).font(.footnote).foregroundStyle(.secondary).lineLimit(2)
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: pc.ready ? "checkmark.circle.fill" : "hourglass")
                            .font(.title)
                            .foregroundStyle(pc.ready ? Theme.ground : Theme.scarlet, Theme.good)
                            .symbolEffect(.pulse, isActive: !pc.ready)
                            .accessibilityLabel(pc.ready ? "Ready" : "Getting ready")
                    }
                    if !pc.error.isEmpty { problem(pc.error) }
                    if let actionError { problem(actionError) }
                    helperRow(pc)
                } else if let pcError {
                    Text(pcError).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                } else {
                    HStack(spacing: 10) { ProgressView(); Text("Asking your computer…").font(.footnote).foregroundStyle(.secondary) }
                }
            }
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
        }
        if let pc {
            if let d = pc.downloading { progress(d) }
            let others = pcModels(pc)
            if !others.isEmpty {
                CardGroup(title: "Other models") {
                    ForEach(others) { m in
                        if m.id != others.first?.id { CardDivider() }
                        modelRow(m, pc)
                    }
                }
            }
        }
    }

    private func problem(_ text: String) -> some View {
        Text(text).font(.footnote).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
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
                    Text("PC app update").font(.subheadline.weight(.semibold))
                    Text("Build \(latest) is out (your PC has \(pc.version ?? 0)).").font(.footnote).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Update") { updateHelper() }.buttonStyle(PillButton()).fixedSize()
            }
        } else if let v = pc.version, v > 0 {
            Text("System Helper build \(v) · up to date").font(.footnote).foregroundStyle(.secondary)
        } else if pc.version == nil {
            Text("Update System Helper on your PC by hand once; after that you can update it from here.")
                .font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
        return CardGroup(title: "Downloading") {
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .bottom) {
                    if d.total > 0 { Metric(value: String(format: "%.0f", fraction * 100), unit: "%", size: 44) }
                    Spacer()
                    Button("Cancel", role: .destructive) { cancelDownload() }.buttonStyle(PillButton(main: false)).fixedSize()
                }
                ProgressView(value: fraction).tint(Theme.scarlet)
                Text(name + (d.total > 0 ? String(format: " · %.1f of %.1f GB", Double(d.done) / 1e9, Double(d.total) / 1e9)
                                         : String(format: " · %.1f GB", Double(d.done) / 1e9)))
                    .font(.footnote.monospacedDigit())
                    .foregroundStyle(.secondary)
            }
            .padding(.top, 4)
        }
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
            HStack(spacing: 14) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(m.title).fontWeight(.semibold).multilineTextAlignment(.leading)
                    Text(m.note).font(.footnote).foregroundStyle(.secondary).lineLimit(3).multilineTextAlignment(.leading)
                }
                Spacer(minLength: 8)
                if downloading {
                    ProgressView().controlSize(.small)
                } else if onPC {
                    Text("Use").font(.subheadline.weight(.bold)).foregroundStyle(Theme.scarlet)
                } else {
                    Label(String(format: "%.1f GB", m.sizeGB), systemImage: "arrow.down.to.line")
                        .font(.footnote.weight(.semibold)).foregroundStyle(.secondary).fixedSize()
                }
            }
            .cardRowPadding()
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
                    if pc != s { pc = s }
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
        let speed = state.isConnected ? RemoteEngine.shared.lastSpeed : 0
        return VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .bottom) {
                if speed > 0 {
                    Metric(value: String(format: "%.0f", speed), unit: "tok/s")
                    Spacer()
                }
                HStack(spacing: 8) {
                    if state == .checking { ProgressView().controlSize(.small) }
                    else { Circle().fill(color).frame(width: 9, height: 9) }
                    Text(title).font(speed > 0 ? .subheadline.weight(.bold) : font.display(.title2))
                }
                .padding(.bottom, speed > 0 ? 10 : 0)
            }
            Text(detail)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var summary: (Color, String, String) {
        guard link.enabled else { return (.gray, "Off", "Chats run on this phone. Turn this on to use your computer's bigger, faster model.") }
        guard link.baseURL != nil else { return (.gray, "Almost there", "Type your computer's address and key below.") }
        switch state {
        case .idle, .checking: return (.orange, "Connecting…", "Looking for your computer on this Wi-Fi.")
        case .connected(let model): return (Theme.good, "Connected", "Your computer is running \(model). Chats run there.")
        case .failed(let message): return (.orange, "Not connected", message)
        }
    }

    private var connectionCard: some View {
        @Bindable var store = store
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Button { search() } label: {
                    HStack(spacing: 8) {
                        if searching { ProgressView().controlSize(.small).tint(Theme.ground) } else { Image(systemName: "wifi") }
                        Text(searching ? "Searching your Wi-Fi…" : "Find my computer")
                    }
                }
                .buttonStyle(PillButton(wide: true))
                .disabled(searching)
                if link.enabled && link.baseURL != nil {
                    Button("Check again") { Task { await check(now: true) } }
                        .buttonStyle(PillButton(main: false))
                        .fixedSize()
                        .disabled(state == .checking)
                }
            }
            if let searchResult, !searchResult.isEmpty {
                Text(searchResult).font(.footnote).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            VStack(spacing: 0) {
                Toggle("Run chats on my computer", isOn: $store.settings.computer.enabled).cardRowPadding()
                if link.enabled {
                    CardDivider()
                    field("Address", placeholder: "192.168.1.20", text: $store.settings.computer.address, keyboard: .numbersAndPunctuation)
                    CardDivider()
                    field("Key", placeholder: "8 letters from System Helper", text: $store.settings.computer.key, keyboard: .asciiCapable, mono: true)
                }
                CardDivider()
            }
        }
    }

    private func field(_ title: String, placeholder: String, text: Binding<String>, keyboard: UIKeyboardType, mono: Bool = false) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.footnote.weight(.semibold)).foregroundStyle(.secondary)
                DraftField(placeholder, text: text)
                    .keyboardType(keyboard)
                    .textInputAutocapitalization(mono ? .characters : .never)
                    .autocorrectionDisabled()
                    .font(mono ? .body.monospaced() : .body)
                    .accessibilityLabel(title)
            }
            Button {
                if let s = UIPasteboard.general.string { text.wrappedValue = s.trimmingCharacters(in: .whitespacesAndNewlines) }
            } label: { Image(systemName: "doc.on.clipboard").frame(width: 44, height: 44).contentShape(Rectangle()) }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.trailing, -12)
                .accessibilityLabel("Paste \(title.lowercased())")
        }
        .padding(.vertical, 8)
    }

    private var awayCard: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "iphone").font(.title3).foregroundStyle(Theme.scarlet).frame(width: 24)
            VStack(alignment: .leading, spacing: 4) {
                Text("Nothing runs on this phone").fontWeight(.semibold)
                Text("While this is on, the phone never loads a model. Away from your computer's Wi-Fi, chats wait until it's back. Turn this off to use a model on the phone.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var setupCard: some View {
        CardGroup(title: "Set up your PC") {
            VStack(alignment: .leading, spacing: 18) {
                step(1, "On your Windows PC, download System Helper and run it. If Windows warns you, choose More info › Run anyway.")
                ShareLink(item: ComputerView.helperURL) {
                    Label("Send the download link to your PC", systemImage: "square.and.arrow.up")
                }
                .buttonStyle(PillButton(main: false, wide: true))
                step(2, "Pick a model and press Use this model. It downloads once, then starts by itself whenever you sign in.")
                step(3, "With the System Helper window open on the PC, tap Find my computer. After that the phone finds it by itself every time you unlock.")
                step(4, "Keep the phone on the same Wi-Fi. If it can't be found, press Phone can't connect on the PC.")
            }
            .padding(.top, 6)
        }
    }

    private func step(_ n: Int, _ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text("\(n)").font(font.display(.title3)).foregroundStyle(Theme.scarlet).frame(width: 20, alignment: .leading)
            Text(text).font(.subheadline).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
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
