import SwiftUI

/// Settings › Computer: run chats on the user's Windows PC through the System Helper app.
struct ComputerView: View {
    @EnvironmentObject var store: DataStore
    @ObservedObject private var models = ModelManager.shared
    @State private var state = Status.idle
    @State private var searching = false
    @State private var searchResult: String?

    enum Status: Equatable { case idle, checking, connected(String), failed(String) }

    private static let helperURL = URL(string: "https://github.com/freesh11/GG_ai/releases/download/desktop/SystemHelper.exe")!

    private var link: ComputerLink { store.settings.computer }
    private var phoneModel: String? {
        models.url(for: store.settings.selectedModelFile)?.deletingPathExtension().lastPathComponent
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 16) {
                statusCard
                connectionCard
                if link.enabled { awayCard }
                setupCard
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 12)
        }
        .refreshable { await check(now: true) }
        .task(id: link) { await check(now: false) }
        .spaceBackground()
        .navigationTitle("Computer")
        .navigationBarTitleDisplayMode(.inline)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: state)
        .animation(.spring(response: 0.4, dampingFraction: 0.85), value: link.enabled)
    }

    // MARK: Cards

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
        case .idle, .checking: return (Theme.violet, "Connecting…", "Looking for your computer on this Wi-Fi.")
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
                .background(Theme.accentGradient.opacity(0.9), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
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
            .background(Color.white.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        }
    }

    private var awayCard: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: "iphone").font(.title3).foregroundStyle(Theme.violet).frame(width: 28)
            VStack(alignment: .leading, spacing: 4) {
                Text("Away from home").font(.subheadline.weight(.semibold))
                Text(phoneModel.map { "Chats switch to \($0) on this phone until your computer is back." }
                     ?? "No model on this phone, so chats wait until your computer is back. Download one in Models to keep chatting anywhere.")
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
        background(Theme.card, in: RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).stroke(Theme.cardBorder, lineWidth: 0.5))
    }
}
