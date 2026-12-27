import SwiftUI

struct SettingsView: View {
    @Environment(DataStore.self) private var store
    @State private var confirmRestore = false
    /// Whole day: a value that differs every time made this page redraw on every tab change.
    @State private var birthPick = Calendar.current.startOfDay(for: Date())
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
        @Bindable var store = store
        let _ = Probe.hit("Settings")
        NavigationStack {
            CardPage(title: "Settings") {
                CardGroup(title: "You", footer: "Replaces {{user}} in cards and prompts.") {
                    FieldRow(title: "Your name") { DraftField("Your name", text: $store.settings.persona.name) }
                    CardDivider()
                    FieldRow(title: "About you (optional)") {
                        DraftField("looks, personality…", text: $store.settings.persona.description, lines: 1...6)
                    }
                }

                CardGroup(title: "NSFW", footer: store.settings.birthDate == nil
                          ? "Enter your birthday to unlock NSFW (18+ only). It can't be changed later."
                          : store.settings.nsfw
                            ? "On: characters can write explicit adult scenes with explicit language, only ever between adults."
                            : "Off: romance stays non-explicit and fades to black.") {
                    if let birth = store.settings.birthDate {
                        ValueRow(title: "Birthday", value: birth.formatted(date: .long, time: .omitted))
                        CardDivider()
                        if store.settings.isAdult {
                            Toggle("NSFW", isOn: $store.settings.matureContent).cardRowPadding()
                        } else {
                            Text("NSFW is only for adults 18 and over.").foregroundStyle(.secondary).cardRowPadding()
                        }
                    } else {
                        DatePicker("Birthday", selection: $birthPick, in: ...Date(), displayedComponents: .date).cardRowPadding()
                        CardDivider()
                        Button("Confirm birthday") { confirmBirthday = true }
                            .disabled(Calendar.current.isDateInToday(birthPick)) // it's permanent, so not before a date is picked
                            .buttonStyle(CardRowButton())
                    }
                }
                .alert("Is \(birthPick.formatted(date: .long, time: .omitted)) your birthday?", isPresented: $confirmBirthday) {
                    Button("Confirm") { store.settings.birthDate = Calendar.current.startOfDay(for: birthPick) }
                    Button("Cancel", role: .cancel) {}
                } message: { Text("You can't change it later.") }

                CardGroup(title: "Calculator lock", footer: store.settings.unlockCode.isEmpty
                          ? "No code: the app opens straight to your chats."
                          : "The app opens as a working calculator. Type \(store.settings.unlockCode) and press = to open your chats. It locks again whenever you leave the app, or tap the lock on the Chats screen. Clear the code to turn this off.") {
                    FieldRow(title: "Unlock code") {
                        TextField("None", text: Binding(
                            get: { store.settings.unlockCode },
                            set: { store.settings.unlockCode = String($0.filter { ("0"..."9").contains($0) }.prefix(9)) }))
                            .keyboardType(.numberPad)
                    }
                }

                CardGroup {
                    NavRow(title: "Computer", subtitle: "Run chats on your Windows PC over Wi\u{2011}Fi: bigger, faster models.",
                           value: store.settings.computer.enabled ? "On" : "Off", icon: "desktopcomputer") {
                        ComputerView()
                    }
                }

                CardGroup(title: "Reply styles", footer: "Long-press a style to delete it.") {
                    PickerRow(title: "Default style", selection: $store.settings.defaultPresetID) {
                        ForEach(store.settings.presets) { p in Text(p.name).tag(p.id) }
                    }
                    ForEach($store.settings.presets) { $preset in
                        CardDivider()
                        NavRow(title: preset.name,
                               subtitle: "\(preset.maxTokens) tokens · temp \(String(format: "%.2f", preset.temperature))") {
                            PresetEditor(preset: $preset)
                        }
                        .contextMenu {
                            if store.settings.presets.count > 1 {
                                Button(role: .destructive) { deletePreset(preset.id) } label: { Label("Delete style", systemImage: "trash") }
                            }
                        }
                    }
                    CardDivider()
                    Button("Add style") {
                        var p = StylePreset.chai
                        p.id = UUID()
                        p.name = "My style"
                        store.settings.presets.append(p)
                    }
                    .buttonStyle(CardRowButton())
                    CardDivider()
                    Button("Restore Chai and Janitor styles") { confirmRestore = true }
                        .buttonStyle(CardRowButton())
                        .confirmationDialog("Put Chai and Janitor back to how they came?", isPresented: $confirmRestore, titleVisibility: .visible) {
                            Button("Restore", role: .destructive, action: restoreStyles)
                        } message: { Text("Your changes to those two styles are lost. Your own styles stay.") }
                }

                CardGroup(title: "Chats") {
                    NavRow(title: "Font", value: store.settings.appFont.title) { FontPickerView() }
                    CardDivider()
                    PickerRow(title: "Chat text size", selection: $store.settings.generation.chatTextSize) {
                        Text("Small").tag(0)
                        Text("Default").tag(1)
                        Text("Large").tag(2)
                        Text("Extra large").tag(3)
                    }
                    CardDivider()
                    Toggle("Keep characters true to their card", isOn: $store.settings.generation.characterAnchor).cardRowPadding()
                    CardDivider()
                    Toggle("Buzz when a reply arrives", isOn: $store.settings.generation.hapticOnReply).cardRowPadding()
                    if store.feedbackCount >= 0 && FileManager.default.fileExists(atPath: store.feedbackURL.path) {
                        CardDivider()
                        ShareLink("Share reply feedback", item: store.feedbackURL).buttonStyle(CardRowButton())
                    }
                }

                CardGroup(title: onComputer ? "Model · on your computer" : "Model", footer: onComputer
                          ? "Computer is on, so context size, GPU and compact memory run your PC's engine; changing them restarts it there. A PC can usually handle 16384 or more."
                          : "Bigger context remembers more but uses more memory and gets slower. 4096–8192 is the sweet spot on a phone. If replies show junk like <|eot_id|> or the model talks as you, set the template by hand.") {
                    PickerRow(title: "Context size", selection: $store.settings.generation.contextSize) {
                        ForEach(contextSizes, id: \.self) { Text("\($0) tokens").tag($0) }
                    }
                    // The computer's model always uses its own chat format, so this only matters for the phone.
                    if !onComputer {
                        CardDivider()
                        PickerRow(title: "Chat template", selection: $store.settings.generation.templateOverride) {
                            ForEach(templates, id: \.0) { Text($0.1).tag($0.0) }
                        }
                    }
                    CardDivider()
                    Toggle(onComputer ? "Use GPU" : "Use GPU (Metal)", isOn: $store.settings.generation.useGPU).cardRowPadding()
                    CardDivider()
                    Toggle("Fast compact memory (8-bit cache)", isOn: $store.settings.generation.compactCache).cardRowPadding()
                    CardDivider()
                    Toggle("Show text while it's written", isOn: $store.settings.generation.streamText).cardRowPadding()
                    CardDivider()
                    Toggle("Long-term memory", isOn: $store.settings.generation.memory).cardRowPadding()
                }
                .onChange(of: engineSettings) { _, _ in
                    if onComputer { Task { await ComputerControl.syncSettings(store: store) } }
                }

                CardGroup(title: "Sampling", footer: "Temperature and reply length are set per style. DRY stops the model repeating the same phrases across replies.") {
                    SliderRow(title: "Min-P", value: $store.settings.generation.minP, range: 0...0.3, step: 0.01)
                    CardDivider()
                    SliderRow(title: "Top-P", value: $store.settings.generation.topP, range: 0.5...1, step: 0.01)
                    CardDivider()
                    StepperRow(title: "Top-K", value: $store.settings.generation.topK, range: 0...200, step: 5, zero: "off")
                    CardDivider()
                    SliderRow(title: "Repetition penalty", value: $store.settings.generation.repeatPenalty, range: 1...1.3, step: 0.01)
                    CardDivider()
                    StepperRow(title: "Repetition window", value: $store.settings.generation.repeatLastN, range: 0...2048, step: 64)
                    CardDivider()
                    SliderRow(title: "DRY strength (0 = off)", value: $store.settings.generation.dryMultiplier, range: 0...2, step: 0.05)
                    CardDivider()
                    Button("Reset sampling to defaults") {
                        // Only the sampling values; this used to reset memory, GPU, text size and stop strings too.
                        var g = store.settings.generation
                        let d = GenerationSettings()
                        g.minP = d.minP; g.topP = d.topP; g.topK = d.topK
                        g.repeatPenalty = d.repeatPenalty; g.repeatLastN = d.repeatLastN
                        g.dryMultiplier = d.dryMultiplier; g.dryBase = d.dryBase; g.dryAllowedLength = d.dryAllowedLength
                        store.settings.generation = g
                    }
                    .buttonStyle(CardRowButton())
                }

                CardGroup(title: "Stop strings", footer: "One per line. The reply is cut right before any of these. Good for phrases the model keeps ending with. {{user}} and {{char}} work here. Your-name lines like “\(store.settings.persona.name):” are always added.") {
                    // Empty lines are kept while you type; whatever reads the list skips them.
                    DraftField("e.g. What do you say", text: Binding(
                        get: { store.settings.generation.stopStrings.joined(separator: "\n") },
                        set: { store.settings.generation.stopStrings = $0.components(separatedBy: "\n") }), lines: 3...10)
                        .accessibilityLabel("Stop strings, one per line")
                        .font(.callout.monospaced())
                        .padding(16)
                        .background(Theme.surface, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                }

                UpdateSection()
            }
            .toolbar(.hidden, for: .navigationBar)
            .navigationTitle("Settings")
        }
    }

    private func restoreStyles() {
        for p in [StylePreset.chai, StylePreset.janitor] {
            if let i = store.settings.presets.firstIndex(where: { $0.id == p.id }) {
                store.settings.presets[i] = p
            } else {
                store.settings.presets.append(p)
            }
        }
    }

    private func deletePreset(_ id: UUID) {
        guard store.settings.presets.count > 1 else { return }
        store.settings.presets.removeAll { $0.id == id }
        if !store.settings.presets.contains(where: { $0.id == store.settings.defaultPresetID }) {
            store.settings.defaultPresetID = store.settings.presets[0].id
        }
    }
}

struct PresetEditor: View {
    @Binding var preset: StylePreset

    var body: some View {
        CardPage {
            CardGroup(title: "Name") {
                DraftField("Name", text: $preset.name).cardRowPadding()
            }
            CardGroup(title: "Replies", footer: "About 100–150 tokens feels like Chai; 300–400 feels like Janitor.") {
                StepperRow(title: "Max reply length, tokens", value: $preset.maxTokens, range: 32...4096, step: 16)
                CardDivider()
                SliderRow(title: "Temperature", value: $preset.temperature, range: 0...2, step: 0.05)
                CardDivider()
                Toggle("Cut unfinished last sentence", isOn: $preset.trimIncomplete).cardRowPadding()
            }
            CardGroup(title: "System prompt", footer: "Goes at the top, before the character. Use {{char}} and {{user}}.") {
                DraftField("System prompt", text: $preset.systemPrompt, lines: 6...30).cardRowPadding()
            }
            CardGroup(title: "Author's note", footer: "Sent right before every reply. Short instructions here work best on small models, e.g. how replies should end.") {
                DraftField("Author's note", text: $preset.authorsNote, lines: 2...10).cardRowPadding()
            }
        }
        .navigationTitle(preset.name)
        .navigationBarTitleDisplayMode(.inline)
    }
}

