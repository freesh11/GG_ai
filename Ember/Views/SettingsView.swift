import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var store: DataStore
    @State private var stopText = ""
    @State private var birthPick = Date()
    @State private var confirmBirthday = false

    private let contextSizes = [2048, 4096, 6144, 8192, 12288, 16384, 24576, 32768]
    private var onComputer: Bool { store.settings.computer.enabled }
    private var engineSettings: [Int] {
        let g = store.settings.generation
        return [g.contextSize, g.compactCache ? 1 : 0, g.useGPU ? 1 : 0]
    }
    private let templates: [(String, String)] = [
        ("", "Auto (from model)"), ("llama3", "Llama 3 (Stheno, Lumimaid)"), ("chatml", "ChatML (Mag-Mell, Lyra, Hermes)"),
        ("mistral-v7", "Mistral v7"), ("mistral-v3-tekken", "Mistral v3 Tekken"), ("gemma", "Gemma"), ("phi3", "Phi 3"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Your name", text: $store.settings.persona.name)
                    TextField("About you (optional): looks, personality…", text: $store.settings.persona.description, axis: .vertical)
                        .lineLimit(2...6)
                } header: { Text("You") } footer: { Text("Replaces {{user}} in cards and prompts.") }

                Section {
                    if let birth = store.settings.birthDate {
                        LabeledContent("Birthday", value: birth.formatted(date: .long, time: .omitted))
                        if store.settings.isAdult {
                            Toggle("NSFW", isOn: $store.settings.matureContent)
                        } else {
                            Text("NSFW is only for adults 18 and over.").foregroundStyle(.secondary)
                        }
                    } else {
                        DatePicker("Birthday", selection: $birthPick, in: ...Date(), displayedComponents: .date)
                        Button("Confirm birthday") { confirmBirthday = true }
                    }
                } header: { Text("NSFW") } footer: {
                    Text(store.settings.birthDate == nil
                         ? "Enter your birthday to unlock NSFW (18+ only). It can't be changed later."
                         : store.settings.nsfw
                           ? "On: characters can write explicit adult scenes with explicit language, only ever between adults."
                           : "Off: romance stays non-explicit and fades to black.")
                }
                .alert("Is \(birthPick.formatted(date: .long, time: .omitted)) your birthday?", isPresented: $confirmBirthday) {
                    Button("Confirm") { store.settings.birthDate = Calendar.current.startOfDay(for: birthPick) }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("You can't change it later.") }

                Section {
                    TextField("Unlock code", text: Binding(
                        get: { store.settings.unlockCode },
                        set: { store.settings.unlockCode = String($0.filter(\.isNumber).prefix(9)) }))
                        .keyboardType(.numberPad)
                } header: { Text("Calculator lock") } footer: {
                    Text(store.settings.unlockCode.isEmpty
                         ? "No code: the app opens straight to your chats."
                         : "The app opens as a working calculator. Type \(store.settings.unlockCode) and press = to open your chats. It locks again whenever you leave the app, or tap the lock on the Chats screen. Clear the code to turn this off.")
                }

                Section {
                    NavigationLink { ComputerView() } label: {
                        LabeledContent {
                            Text(store.settings.computer.enabled ? "On" : "Off")
                        } label: {
                            Label("Computer", systemImage: "desktopcomputer")
                        }
                    }
                } footer: { Text("Run chats on your Windows PC over Wi-Fi: bigger, faster models.") }

                Section("Reply styles") {
                    Picker("Default style", selection: $store.settings.defaultPresetID) {
                        ForEach(store.settings.presets) { p in Text(p.name).tag(p.id) }
                    }
                    ForEach($store.settings.presets) { $preset in
                        NavigationLink { PresetEditor(preset: $preset) } label: {
                            VStack(alignment: .leading) {
                                Text(preset.name)
                                Text("\(preset.maxTokens) tokens · temp \(String(format: "%.2f", preset.temperature))")
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                    .onDelete { idx in
                        guard store.settings.presets.count - idx.count >= 1 else { return }
                        store.settings.presets.remove(atOffsets: idx)
                        if !store.settings.presets.contains(where: { $0.id == store.settings.defaultPresetID }) {
                            store.settings.defaultPresetID = store.settings.presets[0].id
                        }
                    }
                    NavigationLink {
                        FontPickerView()
                    } label: {
                        HStack {
                            Text("Font")
                            Spacer()
                            Text(store.settings.appFont.title).font(store.settings.appFont.font(.body)).foregroundStyle(.secondary)
                        }
                    }
                    Toggle("Keep characters true to their card", isOn: $store.settings.generation.characterAnchor)
                    Picker("Chat text size", selection: $store.settings.generation.chatTextSize) {
                        Text("Small").tag(0)
                        Text("Default").tag(1)
                        Text("Large").tag(2)
                        Text("Extra large").tag(3)
                    }
                    Toggle("Buzz when a reply arrives", isOn: $store.settings.generation.hapticOnReply)
                    Button("Add style") {
                        var p = StylePreset.chai
                        p.id = UUID()
                        p.name = "My style"
                        store.settings.presets.append(p)
                    }
                    Button("Restore Chai and Janitor styles") {
                        for p in [StylePreset.chai, StylePreset.janitor] {
                            if let i = store.settings.presets.firstIndex(where: { $0.id == p.id }) {
                                store.settings.presets[i] = p
                            } else {
                                store.settings.presets.append(p)
                            }
                        }
                    }
                }

                Section {
                    TextEditor(text: $stopText)
                        .frame(minHeight: 90)
                        .font(.callout.monospaced())
                        .onChange(of: stopText) { _, t in
                            store.settings.generation.stopStrings = t.components(separatedBy: "\n").filter { !$0.isEmpty }
                        }
                } header: { Text("Stop strings (one per line)") } footer: {
                    Text("The reply is cut right before any of these. Good for phrases the model keeps ending with. {{user}} and {{char}} work here. Your-name lines like “\(store.settings.persona.name):” are always added.")
                }

                Section {
                    slider("Min-P", value: $store.settings.generation.minP, range: 0...0.3, step: 0.01)
                    slider("Top-P", value: $store.settings.generation.topP, range: 0.5...1, step: 0.01)
                    Stepper("Top-K: \(store.settings.generation.topK == 0 ? "off" : "\(store.settings.generation.topK)")",
                            value: $store.settings.generation.topK, in: 0...200, step: 5)
                    slider("Repetition penalty", value: $store.settings.generation.repeatPenalty, range: 1...1.3, step: 0.01)
                    Stepper("Repetition window: \(store.settings.generation.repeatLastN)",
                            value: $store.settings.generation.repeatLastN, in: 0...2048, step: 64)
                    slider("DRY strength (0 = off)", value: $store.settings.generation.dryMultiplier, range: 0...2, step: 0.05)
                } header: { Text("Sampling") } footer: {
                    Text("Temperature and reply length are set per style. DRY stops the model repeating the same phrases across replies.")
                }

                Section {
                    Picker("Context size", selection: $store.settings.generation.contextSize) {
                        ForEach(contextSizes, id: \.self) { Text("\($0) tokens").tag($0) }
                    }
                    // The computer's model always uses its own chat format, so this only matters for the phone.
                    if !onComputer {
                        Picker("Chat template", selection: $store.settings.generation.templateOverride) {
                            ForEach(templates, id: \.0) { Text($0.1).tag($0.0) }
                        }
                    }
                    Toggle(onComputer ? "Use GPU" : "Use GPU (Metal)", isOn: $store.settings.generation.useGPU)
                    Toggle("Fast compact memory (8-bit cache)", isOn: $store.settings.generation.compactCache)
                    Toggle("Show text while it's written", isOn: $store.settings.generation.streamText)
                    Toggle("Long-term memory", isOn: $store.settings.generation.memory)
                } header: { Text(onComputer ? "Model · on your computer" : "Model") } footer: {
                    Text(onComputer
                         ? "Computer is on, so context size, GPU and compact memory run your PC's engine; changing them restarts it there. A PC can usually handle 16384 or more."
                         : "Bigger context remembers more but uses more memory and gets slower. 4096–8192 is the sweet spot on a phone. If replies show junk like <|eot_id|> or the model talks as you, set the template by hand.")
                }
                .onChange(of: engineSettings) { _, _ in
                    if onComputer { Task { await ComputerControl.syncSettings(store: store) } }
                }

                UpdateSection()

                Section {
                    Button("Reset sampling to defaults") {
                        let keepCtx = store.settings.generation.contextSize
                        let keepTemplate = store.settings.generation.templateOverride
                        store.settings.generation = GenerationSettings()
                        store.settings.generation.contextSize = keepCtx
                        store.settings.generation.templateOverride = keepTemplate
                        stopText = store.settings.generation.stopStrings.joined(separator: "\n")
                    }
                }
            }
            .spaceBackground()
            .glassNavBar()
            .navigationTitle("Settings")
            .onAppear { stopText = store.settings.generation.stopStrings.joined(separator: "\n") }
        }
    }

    private func slider(_ title: String, value: Binding<Double>, range: ClosedRange<Double>, step: Double) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(title)
                Spacer()
                Text(String(format: "%.2f", value.wrappedValue)).monospacedDigit().foregroundStyle(.secondary)
            }
            Slider(value: value, in: range, step: step)
        }
    }
}

struct PresetEditor: View {
    @Binding var preset: StylePreset

    var body: some View {
        Form {
            Section { TextField("Name", text: $preset.name) }
            Section {
                Stepper("Max reply length: \(preset.maxTokens) tokens", value: $preset.maxTokens, in: 32...4096, step: 16)
                VStack(alignment: .leading) {
                    HStack {
                        Text("Temperature")
                        Spacer()
                        Text(String(format: "%.2f", preset.temperature)).monospacedDigit().foregroundStyle(.secondary)
                    }
                    Slider(value: $preset.temperature, in: 0...2, step: 0.05)
                }
                Toggle("Cut unfinished last sentence", isOn: $preset.trimIncomplete)
            } footer: {
                Text("About 100–150 tokens feels like Chai; 300–400 feels like Janitor.")
            }
            Section {
                TextField("System prompt", text: $preset.systemPrompt, axis: .vertical).lineLimit(6...30)
            } header: { Text("System prompt") } footer: {
                Text("Goes at the top, before the character. Use {{char}} and {{user}}.")
            }
            Section {
                TextField("Author's note", text: $preset.authorsNote, axis: .vertical).lineLimit(2...10)
            } header: { Text("Author's note") } footer: {
                Text("Sent right before every reply. Short instructions here work best on small models, e.g. how replies should end.")
            }
        }
        .spaceBackground()
        .navigationTitle(preset.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

