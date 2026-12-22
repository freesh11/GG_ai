import SwiftUI
import UIKit

struct ChatView: View {
    @EnvironmentObject var store: DataStore
    @EnvironmentObject var models: ModelManager
    @ObservedObject private var controller: ChatController
    let characterID: UUID

    @State private var input = ""
    @State private var editingMessage: ChatMessage? = nil
    @State private var showNote = false
    @State private var showEditor = false
    @State private var confirmReset = false
    @State private var shareItem: ShareItem? = nil
    @FocusState private var inputFocused: Bool

    init(characterID: UUID, store: DataStore, models: ModelManager) {
        self.characterID = characterID
        // Shared per character, so a reply in progress keeps going while the chat screen is closed or locked.
        controller = ChatController.shared(for: characterID, store: store, models: models)
    }

    private var card: CharacterCard? { store.character(characterID) }
    private var chat: Chat? { store.chats[characterID] }
    private var persona: String { store.settings.persona.name }

    var body: some View {
        Group {
            if let card, let chat {
                content(card: card, chat: chat)
            } else if card != nil {
                ProgressView()
            } else {
                ContentUnavailableView("Character not found", systemImage: "person.slash")
            }
        }
        .onAppear {
            // Creates the chat (with the greeting) the first time it's opened.
            if let card { _ = store.chat(for: card) }
            controller.prewarm()
        }
    }

    private func content(card: CharacterCard, chat: Chat) -> some View {
        Group {
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 18) {
                        ForEach(Array(chat.messages.enumerated()), id: \.element.id) { index, msg in
                            if controller.isGenerating && controller.streamingTargetID == msg.id {
                                streamingRow(card: card)
                            } else {
                                MessageRow(message: msg, card: card, persona: persona,
                                           isLast: index == chat.messages.count - 1,
                                           busy: controller.isGenerating,
                                           onSwipe: { swipe(msg, by: $0) },
                                           onReroll: { controller.reroll() },
                                           onContinue: { controller.continueLast() },
                                           onEdit: { editingMessage = msg },
                                           onDelete: { delete(msg) },
                                           onRewind: { rewind(to: msg, regenerate: false) },
                                           onRegenerateFromHere: { rewind(to: msg, regenerate: true) },
                                           font: store.settings.appFont)
                                // Your messages slide up; replies fade in where the typing bubble was.
                                .transition(msg.role == .user
                                            ? AnyTransition.asymmetric(insertion: AnyTransition.move(edge: .bottom).combined(with: .opacity),
                                                                       removal: AnyTransition.opacity)
                                            : AnyTransition.opacity.combined(with: .scale(scale: 0.96, anchor: .topLeading)))
                            }
                        }
                        if controller.isGenerating,
                           let target = controller.streamingTargetID,
                           !chat.messages.contains(where: { $0.id == target }) {
                            streamingRow(card: card)
                        }
                        Color.clear.frame(height: 1).id("bottom")
                    }
                    .padding(.horizontal, 14)
                    .padding(.top, 14)
                }
                .scrollDismissesKeyboard(.interactively)
                .dynamicTypeSize(store.settings.generation.chatDynamicType)
                .animation(.spring(response: 0.5, dampingFraction: 0.8), value: chat.messages.count)
                .sensoryFeedback(.impact(weight: .light, intensity: 0.5), trigger: chat.messages.count)
                .onChange(of: chat.messages.count) { _, _ in scrollDown(proxy) }
                .onChange(of: controller.streamingText) { _, _ in scrollDown(proxy, animated: false) }
                .onChange(of: inputFocused) { _, focused in
                    if focused { scrollDown(proxy); controller.prewarm() }
                }
                .onAppear { scrollDown(proxy, animated: false) }
                // Again once the keyboard is fully up: the scroll on focus lands before the chat has shrunk.
                .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                    if inputFocused { scrollDown(proxy) }
                }
                // The composer floats: messages scroll behind it, and the last one still ends above it.
                .safeAreaInset(edge: .bottom, spacing: 0) {
                    VStack(spacing: 0) {
                        if let err = controller.errorMessage {
                            HStack(alignment: .top) {
                                Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.scarlet)
                                Text(err).font(.footnote)
                                Spacer()
                                Button { controller.errorMessage = nil } label: {
                                    Image(systemName: "xmark").frame(width: 32, height: 32).contentShape(Rectangle())
                                }
                                .accessibilityLabel("Dismiss")
                            }
                            .padding(12)
                            .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                            .padding(.horizontal, 12)
                        }
                        inputBar
                    }
                }
            }
        }
        .background { SpaceBackground() }
        .toolbar(.hidden, for: .tabBar)
        .glassNavBar()
        .toolbarBackground(.visible, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                HStack(spacing: 8) {
                    AvatarView(characterID: card.id, name: card.name, size: 30)
                    VStack(alignment: .leading, spacing: 0) {
                        Text(card.name).font(store.settings.appFont.font(.subheadline, bold: true)).lineLimit(1)
                        Text(subtitle(chat: chat, card: card)).font(store.settings.appFont.font(.caption2)).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
            }
            ToolbarItem(placement: .topBarTrailing) { chatMenu(card: card, chat: chat) }
        }
        .sheet(item: $editingMessage) { msg in
            EditMessageSheet(text: msg.text) { newText in
                guard var c = self.chat, let i = c.messages.firstIndex(where: { $0.id == msg.id }) else { return }
                c.messages[i].text = newText
                store.updateChat(c)
            }
        }
        .sheet(isPresented: $showNote) {
            AuthorsNoteSheet(note: chat.authorsNote) { note in
                guard var c = self.chat else { return }
                c.authorsNote = note
                store.updateChat(c)
            }
        }
        .sheet(isPresented: Binding(get: { controller.engineReport != nil },
                                    set: { if !$0 { controller.engineReport = nil } })) {
            EngineReportSheet(report: controller.engineReport ?? "")
        }
        .sheet(isPresented: $showEditor) {
            CharacterEditorView(card: card).environmentObject(store)
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url]).presentationDetents([.medium, .large])
        }
        .confirmationDialog("Start a new chat with \(card.name)?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Clear this chat", role: .destructive) { controller.stop(); store.resetChat(for: card) }
        }
    }

    // MARK: Pieces

    private func streamingRow(card: CharacterCard) -> some View {
        HStack(alignment: .top, spacing: 8) {
            AvatarView(characterID: card.id, name: card.name, size: 32)
            VStack(alignment: .leading, spacing: 4) {
                if let text = controller.streamingText, !text.isEmpty {
                    Text(RPText.attributed(text, actionColor: Color(red: 1, green: 0.72, blue: 0.8).opacity(0.85), font: store.settings.appFont))
                } else {
                    TypingDots()
                }
                if let status = controller.status {
                    Text(status).font(.caption2).foregroundStyle(.secondary)
                }
            }
            .padding(12)
            .glassBubble()
            Spacer(minLength: 40)
        }
    }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 8) {
            if !controller.isGenerating {
                Button {
                    controller.suggestReply { suggestion in
                        input = suggestion
                        inputFocused = true
                    }
                } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: 18, weight: .semibold))
                        .frame(width: 44, height: 44)
                        .foregroundStyle(Theme.violet)
                        .background(Theme.card, in: Circle())
                        .background(.ultraThinMaterial, in: Circle())
                        .overlay(Circle().stroke(Theme.cardBorder, lineWidth: 0.5))
                }
                .accessibilityLabel("Suggest my reply")
            }
            TextField(controller.isSuggesting ? "Writing a suggestion…" : "Message", text: $input, axis: .vertical)
                .lineLimit(1...6)
                .font(store.settings.appFont.font(.body))
                .focused($inputFocused)
                .padding(.horizontal, 16)
                .padding(.vertical, 11)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .background(.ultraThinMaterial, in: RoundedRectangle(cornerRadius: 22, style: .continuous)) // blurs messages behind it
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).stroke(Theme.cardBorder, lineWidth: 0.5))
            if controller.isGenerating {
                Button { controller.stop() } label: {
                    Image(systemName: "stop.fill").font(.system(size: 16, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 44, height: 44).background(Theme.scarlet, in: Circle())
                }
                .accessibilityLabel("Stop")
            } else {
                Button {
                    let text = input
                    input = ""
                    controller.send(text)
                } label: {
                    Image(systemName: input.isEmpty ? "ellipsis" : "arrow.up")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: 44, height: 44)
                        .background(Theme.scarlet, in: Circle())
                }
                .accessibilityLabel(input.isEmpty ? "Let them keep talking" : "Send")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
    }

    private func chatMenu(card: CharacterCard, chat: Chat) -> some View {
        Menu {
            Picker("Reply style", selection: Binding(
                get: { chat.presetID ?? card.presetID ?? store.settings.defaultPresetID },
                set: { id in
                    guard var c = self.chat else { return }
                    c.presetID = id
                    store.updateChat(c)
                })) {
                ForEach(store.settings.presets) { p in Text(p.name).tag(p.id) }
            }
            Button { showNote = true } label: { Label("Author's note", systemImage: "note.text") }
            Button { showEditor = true } label: { Label("Edit character", systemImage: "person.text.rectangle") }
            Button { shareChat(card: card, chat: chat) } label: { Label("Share chat as text", systemImage: "square.and.arrow.up") }
            Divider()
            Button(role: .destructive) { confirmReset = true } label: { Label("New chat", systemImage: "arrow.counterclockwise") }
        } label: { Image(systemName: "ellipsis") }
            .accessibilityLabel("Chat options")
    }

    private func subtitle(chat: Chat, card: CharacterCard) -> String {
        let preset = store.settings.preset(chat.presetID ?? card.presetID)
        if let s = controller.lastSpeed { return "\(preset.name) · \(String(format: "%.1f", s)) tok/s" }
        return preset.name
    }

    private func scrollDown(_ proxy: ScrollViewProxy, animated: Bool = true) {
        if animated { withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo("bottom", anchor: .bottom) } }
        else { proxy.scrollTo("bottom", anchor: .bottom) }
    }

    private func swipe(_ msg: ChatMessage, by delta: Int) {
        guard var c = chat, let i = c.messages.firstIndex(where: { $0.id == msg.id }) else { return }
        let next = c.messages[i].selected + delta
        if next >= c.messages[i].swipes.count {
            // Swiping past the last version makes a new one (only for the latest reply).
            if i == c.messages.count - 1 && c.messages[i].role == .character { controller.reroll() }
            return
        }
        guard next >= 0 else { return }
        c.messages[i].selected = next
        store.updateChat(c)
        controller.prewarm()
    }

    /// Deletes everything after a message. For your own message, can also get a fresh reply to it.
    private func rewind(to msg: ChatMessage, regenerate: Bool) {
        guard var c = chat, let i = c.messages.firstIndex(where: { $0.id == msg.id }) else { return }
        if i + 1 < c.messages.count { c.messages.removeSubrange((i + 1)...) }
        store.updateChat(c)
        if regenerate && msg.role == .user {
            controller.send("")
        } else {
            controller.prewarm()
        }
    }

    private func shareChat(card: CharacterCard, chat: Chat) {
        let text = chat.messages.map { m -> String in
            let who = m.role == .user ? persona : card.name
            let body = m.text
                .replacingOccurrences(of: "{{user}}", with: persona, options: .caseInsensitive)
                .replacingOccurrences(of: "{{char}}", with: card.name, options: .caseInsensitive)
            return "\(who): \(body)"
        }.joined(separator: "\n\n")
        shareItem = ShareItem.file(named: "Chat with \(card.name).txt", data: Data(text.utf8))
    }

    private func delete(_ msg: ChatMessage) {
        guard var c = chat else { return }
        c.messages.removeAll { $0.id == msg.id }
        store.updateChat(c)
        controller.prewarm()
    }
}

struct MessageRow: View {
    let message: ChatMessage
    let card: CharacterCard
    let persona: String
    let isLast: Bool
    let busy: Bool
    var onSwipe: (Int) -> Void
    var onReroll: () -> Void
    var onContinue: () -> Void
    var onEdit: () -> Void
    var onDelete: () -> Void
    var onRewind: () -> Void = {}
    var onRegenerateFromHere: () -> Void = {}
    var font: AppFont = .system

    private var displayText: String {
        message.text
            .replacingOccurrences(of: "{{user}}", with: persona, options: .caseInsensitive)
            .replacingOccurrences(of: "{{char}}", with: card.name, options: .caseInsensitive)
    }

    var body: some View {
        if message.role == .user {
            HStack {
                Spacer(minLength: 50)
                Text(RPText.attributed(displayText, actionColor: .white.opacity(0.8), font: font))
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .background(Theme.scarlet, in: UnevenRoundedRectangle(topLeadingRadius: Theme.bubbleRadius, bottomLeadingRadius: Theme.bubbleRadius,
                                                                          bottomTrailingRadius: Theme.bubbleRadius, topTrailingRadius: 4,
                                                                          style: .continuous))
                    .contextMenu { menu }
            }
        } else {
            HStack(alignment: .top, spacing: 8) {
                AvatarView(characterID: card.id, name: card.name, size: 32)
                VStack(alignment: .leading, spacing: 6) {
                    Text(RPText.attributed(displayText, actionColor: Color(red: 1, green: 0.72, blue: 0.8).opacity(0.85), font: font))
                        .textSelection(.enabled)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                        .glassBubble()
                        .contextMenu { menu }
                    if isLast && !busy {
                        HStack(spacing: 0) {
                            swipeButton("chevron.left", "Previous version") { onSwipe(-1) }
                                .disabled(message.selected == 0)
                            Text("\(message.selected + 1)/\(message.swipes.count)")
                                .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            swipeButton("chevron.right", "Next version") { onSwipe(1) }
                            swipeButton("arrow.clockwise", "Reroll", action: onReroll)
                        }
                        .font(.footnote.weight(.semibold))
                    }
                }
                .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { v in
                    guard isLast && !busy, abs(v.translation.width) > abs(v.translation.height) * 2 else { return }
                    if v.translation.width < -60 { onSwipe(1) } else if v.translation.width > 60 { onSwipe(-1) }
                })
                Spacer(minLength: 30)
            }
        }
    }

    private func swipeButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).frame(width: 40, height: 36).contentShape(Rectangle())
        }
        .accessibilityLabel(label)
    }

    @ViewBuilder private var menu: some View {
        Button { UIPasteboard.general.string = displayText } label: { Label("Copy", systemImage: "doc.on.doc") }
        Button(action: onEdit) { Label("Edit", systemImage: "pencil") }
        if isLast && message.role == .character && !busy {
            Button(action: onReroll) { Label("Reroll", systemImage: "arrow.clockwise") }
            Button(action: onContinue) { Label("Continue this reply", systemImage: "text.append") }
        }
        if !isLast && !busy {
            if message.role == .user {
                Button(action: onRegenerateFromHere) { Label("Regenerate from here", systemImage: "arrow.uturn.backward.circle") }
            }
            Button(role: .destructive, action: onRewind) { Label("Delete everything after this", systemImage: "scissors") }
        }
        Button(role: .destructive, action: onDelete) { Label("Delete", systemImage: "trash") }
        Divider()
        Text(message.date.formatted(date: .abbreviated, time: .shortened))
    }
}

struct TypingDots: View {
    // Phase comes from the clock, so parent redraws can't restart or double up the beat.
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.35)) { timeline in
            let phase = Int(timeline.date.timeIntervalSinceReferenceDate / 0.35) % 3
            HStack(spacing: 4) {
                ForEach(0..<3) { i in
                    Circle().frame(width: 7, height: 7)
                        .opacity(phase == i ? 1 : 0.35)
                        .scaleEffect(phase == i ? 1.15 : 0.85)
                        .offset(y: phase == i ? -2 : 0)
                }
            }
            .animation(.easeInOut(duration: 0.35), value: phase)
        }
        .foregroundStyle(Theme.accentGradient)
        .padding(.vertical, 4)
    }
}

struct EditMessageSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var text: String
    var onSave: (String) -> Void

    var body: some View {
        NavigationStack {
            TextEditor(text: $text)
                .scrollContentBackground(.hidden)
                .padding(12)
                .background(Theme.card, in: RoundedRectangle(cornerRadius: 28, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).stroke(Theme.cardBorder, lineWidth: 0.5))
                .padding(16)
                .background { SpaceBackground() }
                .navigationTitle("Edit message")
                .navigationBarTitleDisplayMode(.inline)
                .toolbar {
                    ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                    ToolbarItem(placement: .confirmationAction) { Button("Save") { onSave(text); dismiss() } }
                }
        }
    }
}

struct AuthorsNoteSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State var note: String
    var onSave: (String) -> Void

    var body: some View {
        NavigationStack {
            CardPage(barRoom: false) {
                CardGroup(footer: "Sent right before every reply in this chat, on top of the style preset's note. Small models follow this much better than the system prompt.") {
                    TextField("e.g. Keep replies flirty and short. End on an action.", text: $note, axis: .vertical)
                        .lineLimit(3...10)
                        .cardRowPadding()
                }
            }
            .navigationTitle("Author's note")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { onSave(note); dismiss() } }
            }
        }
    }
}

/// The "--enginechk" tree.
private struct EngineReportSheet: View {
    let report: String
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        NavigationStack {
            ScrollView([.vertical, .horizontal]) {
                Text(report)
                    .font(.system(.footnote, design: .monospaced))
                    .textSelection(.enabled)
                    .padding()
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .spaceBackground()
            .navigationTitle("Engine check")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { UIPasteboard.general.string = report } label: { Image(systemName: "doc.on.doc") }
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
