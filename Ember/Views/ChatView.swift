import SwiftUI
import UIKit

struct ChatView: View {
    @Environment(DataStore.self) private var store
    @Environment(\.appFont) private var font
    private let controller: ChatController
    let characterID: UUID

    @State private var editingMessage: ChatMessage? = nil
    @State private var showNote = false
    @State private var showMemory = false
    @State private var feedbackSaved = false
    @State private var showEditor = false
    @State private var confirmReset = false
    @State private var shareItem: ShareItem? = nil
    @State private var pendingRewind: ChatMessage? = nil
    /// Off while you scroll up to read, so a reply being written doesn't drag you back down.
    @State private var following = true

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

    @ViewBuilder private func content(card: CharacterCard, chat: Chat) -> some View {
        let _ = Probe.hit("Chat")
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 24) {
                    let last = chat.messages.last?.id
                    ForEach(chat.messages) { msg in
                        if controller.isGenerating && controller.streamingTargetID == msg.id {
                            StreamingRow(controller: controller, card: card) { if following { scrollDown(proxy, animated: false) } }
                        } else {
                            MessageRow(message: msg, card: card, persona: persona,
                                       isLast: msg.id == last,
                                       busy: controller.isGenerating,
                                       onSwipe: { swipe(msg, by: $0) },
                                       onReroll: { controller.reroll() },
                                       onContinue: { controller.continueLast() },
                                       onEdit: { editingMessage = msg },
                                       onDelete: { delete(msg) },
                                       onRewind: { pendingRewind = msg },
                                       onRegenerateFromHere: { rewind(to: msg, regenerate: true) },
                                       onRemember: { remember(msg) },
                                       onBranch: { branch(from: msg) },
                                       onFeedback: { thumbsDown(msg, reason: $0) },
                                       font: font)
                            .equatable()
                            // Your messages slide up; a finished reply just stays where it was being written.
                            .transition(msg.role == .user
                                        ? AnyTransition.asymmetric(insertion: AnyTransition.move(edge: .bottom).combined(with: .opacity),
                                                                   removal: AnyTransition.opacity)
                                        : AnyTransition.identity)
                        }
                    }
                    if controller.isGenerating,
                       let target = controller.streamingTargetID,
                       !chat.messages.contains(where: { $0.id == target }) {
                        StreamingRow(controller: controller, card: card) { if following { scrollDown(proxy, animated: false) } }
                            .transition(AnyTransition.identity)
                    }
                    Color.clear.frame(height: 1).id("bottom")
                }
                .padding(.horizontal, 20)
                .padding(.top, 14)
            }
            .openAtBottom(following: following)
            .onAppear {
                // Again after the first layout: until then the heights of a long chat are only guesses.
                scrollDown(proxy, animated: false)
                DispatchQueue.main.async { scrollDown(proxy, animated: false) }
            }
            .modifier(ReadingBack(following: $following))
            .scrollDismissesKeyboard(.interactively)
            .dynamicTypeSize(store.settings.generation.chatDynamicType)
            .animation(.spring(response: 0.4, dampingFraction: 0.85), value: chat.messages.count)
            .sensoryFeedback(.impact(weight: .light, intensity: 0.5), trigger: chat.messages.count)
            .onChange(of: chat.messages.count) { _, _ in if following { scrollDown(proxy) } }
            // Once the keyboard is fully up: a scroll before that lands before the chat has shrunk.
            .onReceive(NotificationCenter.default.publisher(for: UIResponder.keyboardDidShowNotification)) { _ in
                if following { scrollDown(proxy) }
            }
            // The composer floats: messages scroll behind it, and the last one still ends above it.
            .safeAreaInset(edge: .bottom, spacing: 0) {
                VStack(spacing: 0) {
                    if let err = controller.errorMessage {
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(Theme.scarlet).padding(.top, 13)
                            Text(err).font(.footnote).padding(.vertical, 12)
                            Spacer(minLength: 0)
                            Button { controller.errorMessage = nil } label: {
                                Image(systemName: "xmark").frame(width: 44, height: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityLabel("Dismiss")
                        }
                        .padding(.leading, 16)
                        .background(Theme.raised, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .padding(.horizontal, 12)
                    }
                    Composer(controller: controller, onFocus: { controller.prewarm() }, onSend: {
                        following = true
                        scrollDown(proxy)
                    })
                }
            }
        }
        .pageBackground()
        .toolbar(.hidden, for: .tabBar)
        .toolbar(.visible, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .navigationBarTitleDisplayMode(.inline)
        .toolbarRole(.editor) // back arrow without a title, so the name sits right next to it
        .toolbar {
            ToolbarItem(placement: .topBarLeading) {
                HStack(spacing: 10) {
                    AvatarView(characterID: card.id, name: card.name, size: 38)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(card.name).font(font.display(.headline)).lineLimit(1)
                        Text(store.settings.preset(chat.presetID ?? card.presetID).name)
                            .font(font.font(.caption)).foregroundStyle(.secondary).lineLimit(1)
                    }
                    // The bar squeezes a flexible name down to nothing, so give it what the buttons and speed leave over.
                    .frame(maxWidth: UIScreen.main.bounds.width - 255, alignment: .leading)
                    .fixedSize()
                }
                .accessibilityElement(children: .combine)
            }
            .plainInBar()
            ToolbarItem(placement: .topBarTrailing) {
                if let speed = controller.lastSpeed {
                    VStack(alignment: .trailing, spacing: 0) {
                        Text(String(format: "%.1f", speed)).font(font.display(.headline)).monospacedDigit()
                        Text("tok/s").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                    }
                    .fixedSize()
                    .accessibilityElement(children: .combine)
                }
            }
            .plainInBar()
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
        .sheet(isPresented: $showMemory) {
            MemoryView(chat: chat)
        }
        .alert("Feedback saved", isPresented: $feedbackSaved) {
            Button("OK") {}
        } message: { Text("Share it from Settings, under Chats.") }
        .sheet(isPresented: Binding(get: { controller.engineReport != nil },
                                    set: { if !$0 { controller.engineReport = nil } })) {
            EngineReportSheet(report: controller.engineReport ?? "")
        }
        .sheet(isPresented: $showEditor) {
            CharacterEditorView(card: card).environment(store)
        }
        .sheet(item: $shareItem) { item in
            ShareSheet(items: [item.url]).presentationDetents([.medium, .large])
        }
        .confirmationDialog("Start a new chat with \(card.name)?", isPresented: $confirmReset, titleVisibility: .visible) {
            Button("Clear this chat", role: .destructive) { reset(card, forget: false) }
            Button("Clear and forget its memory", role: .destructive) { reset(card, forget: true) }
        } message: { Text("Saved paths go with it. Key moments carry over unless you forget them.") }
        .confirmationDialog("Delete everything after this message?", isPresented: Binding(
            get: { pendingRewind != nil }, set: { if !$0 { pendingRewind = nil } }), titleVisibility: .visible, presenting: pendingRewind) { msg in
            Button("Delete messages", role: .destructive) { rewind(to: msg, regenerate: false) }
        }
    }

    // MARK: Pieces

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
            Picker("Pace", selection: Binding(
                get: { chat.pace ?? "" },
                set: { pace in
                    guard var c = self.chat else { return }
                    c.pace = pace.isEmpty ? nil : pace
                    store.updateChat(c)
                })) {
                Text("Slow").tag("slow")
                Text("Normal pace").tag("")
                Text("Fast").tag("fast")
            }
            .pickerStyle(.menu)
            Button {
                Task {
                    await MemoryKeeper.shared.warm(characterID)
                    showMemory = true
                }
            } label: { Label("Memory", systemImage: "brain") }
            if let paths = chat.branches, !paths.isEmpty {
                Menu {
                    ForEach(paths.reversed()) { path in
                        Button(pathTitle(path)) { switchTo(path) }
                    }
                    Divider()
                    Button("Delete saved paths", role: .destructive) {
                        guard var c = self.chat else { return }
                        c.branches = nil
                        store.updateChat(c)
                    }
                } label: { Label("Saved paths", systemImage: "arrow.triangle.branch") }
                .disabled(controller.isGenerating)
            }
            Button { showNote = true } label: { Label("Author's note", systemImage: "note.text") }
            Button { showEditor = true } label: { Label("Edit character", systemImage: "person.text.rectangle") }
            Button { shareChat(card: card, chat: chat) } label: { Label("Share chat as text", systemImage: "square.and.arrow.up") }
            Divider()
            Button(role: .destructive) { confirmReset = true } label: { Label("New chat", systemImage: "arrow.counterclockwise") }
        } label: { Image(systemName: "ellipsis") }
            .accessibilityLabel("Chat options")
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

    private func reset(_ card: CharacterCard, forget: Bool) {
        controller.stop()
        store.resetChat(for: card)
        if forget, let c = chat { MemoryKeeper.shared.edit(c) { $0 = ChatMemory() } }
        following = true
    }

    private func remember(_ msg: ChatMessage) {
        guard let c = chat, let card else { return }
        let who = msg.role == .user ? persona : card.name
        let text = "\(who): \(msg.text.count > 300 ? String(msg.text.prefix(300)) + "…" : msg.text)"
        MemoryKeeper.shared.edit(c) { $0.moments = ($0.moments ?? []) + [.init(text: text, pinned: true)] }
        UINotificationFeedbackGenerator().notificationOccurred(.success)
    }

    private func thumbsDown(_ msg: ChatMessage, reason: String) {
        guard let c = chat, let card, let i = c.messages.firstIndex(where: { $0.id == msg.id }) else { return }
        let yours = c.messages[..<i].last(where: { $0.role == .user })?.text ?? "(none)"
        let style = store.settings.preset(c.presetID ?? card.presetID).name
        store.addFeedback("""
        \(Date().formatted(date: .abbreviated, time: .shortened)) · \(card.name) · \(style) · \(reason)
        \(persona): \(yours)
        \(card.name): \(msg.text)
        """)
        feedbackSaved = true
    }

    // MARK: Branches

    private func snapshot(_ c: Chat) -> Branch {
        let m = MemoryKeeper.shared.memory(for: c)
        return Branch(messages: c.messages, summary: m.summary, facts: m.facts,
                      summarizedCount: m.summarizedCount, people: m.people ?? [])
    }

    /// Keeps the whole chat as a saved path, then carries on from this message.
    private func branch(from msg: ChatMessage) {
        guard !controller.isGenerating, var c = chat, let i = c.messages.firstIndex(where: { $0.id == msg.id }) else { return }
        c.branches = (c.branches ?? []) + [snapshot(c)]
        c.messages.removeSubrange((i + 1)...)
        let count = c.messages.count
        MemoryKeeper.shared.edit(c) { m in
            // A summary that already covers the dropped part would leak it into the new path; it's rewritten.
            if m.summarizedCount > count { m.summary = ""; m.facts = MemoryFacts(); m.summarizedCount = 0 }
            m.scene = nil; m.sceneAfter = nil; m.others = nil
        }
        store.updateChat(c)
        controller.prewarm()
    }

    private func switchTo(_ path: Branch) {
        guard !controller.isGenerating, var c = chat else { return }
        var paths = (c.branches ?? []).filter { $0.id != path.id }
        paths.append(snapshot(c))
        c.branches = paths
        c.messages = path.messages
        MemoryKeeper.shared.edit(c) { m in
            m.summary = path.summary; m.facts = path.facts; m.summarizedCount = path.summarizedCount
            m.people = path.people
            m.scene = nil; m.sceneAfter = nil; m.others = nil
        }
        store.updateChat(c)
        controller.prewarm()
    }

    private func pathTitle(_ path: Branch) -> String {
        let last = (path.messages.last?.text ?? "").replacingOccurrences(of: "*", with: "").replacingOccurrences(of: "\n", with: " ")
        return "\(path.messages.count) messages: \(last.prefix(40))"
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

/// The message box. It keeps its own text, so typing redraws only this and not the whole chat.
private struct Composer: View {
    let controller: ChatController
    var onFocus: () -> Void
    var onSend: () -> Void
    @Environment(\.appFont) private var font
    @State private var input: String
    @FocusState private var inputFocused: Bool

    init(controller: ChatController, onFocus: @escaping () -> Void, onSend: @escaping () -> Void) {
        self.controller = controller
        self.onFocus = onFocus
        self.onSend = onSend
        _input = State(initialValue: controller.draft)
    }

    private var empty: Bool { input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }

    var body: some View {
        HStack(alignment: .bottom, spacing: 8) {
            HStack(alignment: .bottom, spacing: 0) {
                Button {
                    controller.suggestReply { suggestion in
                        input = empty ? suggestion : input + " " + suggestion
                        inputFocused = true
                    }
                } label: {
                    Image(systemName: "sparkles")
                        .font(.system(size: 18, weight: .semibold))
                        .foregroundStyle(Theme.scarlet)
                        .frame(width: 48, height: 52)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .disabled(controller.isGenerating)
                .opacity(controller.isGenerating ? 0.4 : 1)
                .accessibilityLabel("Suggest my reply")
                TextField(controller.isSuggesting ? "Writing a suggestion…" : "Message", text: $input, axis: .vertical)
                    .lineLimit(1...6)
                    .font(font.font(.body))
                    .focused($inputFocused)
                    .padding(.vertical, 15)
                    .padding(.trailing, 18)
            }
            .background { RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Theme.raised).shadow(color: .black.opacity(0.5), radius: 14, y: 8) }
            if controller.isGenerating {
                Button { controller.stop() } label: { RoundIcon(icon: "stop.fill", main: true, size: 52) }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Stop")
            } else {
                Button {
                    let text = input
                    input = ""
                    controller.send(text)
                    onSend()
                } label: { RoundIcon(icon: empty ? "ellipsis" : "arrow.up", main: true, size: 52) }
                    .buttonStyle(.plain)
                    .accessibilityLabel(empty ? "Let them keep talking" : "Send")
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 10)
        .onChange(of: input) { _, text in controller.draft = text }
        .onChange(of: inputFocused) { _, focused in if focused { onFocus() } }
    }
}

/// The reply being written. Only this redraws for each new word.
private struct StreamingRow: View {
    let controller: ChatController
    let card: CharacterCard
    /// The text got longer.
    var onGrow: () -> Void
    @Environment(\.appFont) private var font

    var body: some View {
        TheirRow(card: card) {
            Group {
                if let text = controller.streamingText, !text.isEmpty {
                    Text(RPText.attributed(text, actionColor: Theme.action, font: font)).lineSpacing(4)
                } else {
                    TypingDots()
                }
            }
            .theirBubble()
            if let status = controller.status {
                Text(status).font(.caption).foregroundStyle(.secondary)
            }
        }
        .onChange(of: controller.streamingText) { _, _ in onGrow() }
        .onAppear(perform: onGrow)
    }
}

private let theirShape = UnevenRoundedRectangle(topLeadingRadius: 4, bottomLeadingRadius: Theme.bubbleRadius,
                                                bottomTrailingRadius: Theme.bubbleRadius, topTrailingRadius: Theme.bubbleRadius,
                                                style: .continuous)

/// Their side of the chat: the picture by the top of the bubble.
private struct TheirRow<Content: View>: View {
    let card: CharacterCard
    @ViewBuilder var content: Content

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            AvatarView(characterID: card.id, name: card.name, size: 32).accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) { content }
            Spacer(minLength: 24)
        }
    }
}

private extension View {
    func theirBubble() -> some View {
        padding(.horizontal, 15).padding(.vertical, 12).background(Theme.surface, in: theirShape)
    }

    /// Opens a chat on its newest message, and stays there as it grows unless you've scrolled up.
    @ViewBuilder func openAtBottom(following: Bool) -> some View {
        if #available(iOS 18.0, *) {
            defaultScrollAnchor(.bottom, for: .initialOffset)
                .defaultScrollAnchor(following ? .bottom : nil, for: .sizeChanges)
        } else {
            defaultScrollAnchor(.bottom)
        }
    }
}

/// Notices when you scroll up to read, and when you're back at the newest message.
private struct ReadingBack: ViewModifier {
    @Binding var following: Bool

    func body(content: Content) -> some View {
        // shortcut: iOS 17 can't tell, so there a new reply always scrolls down; drop this check when iOS 18 is the minimum.
        if #available(iOS 18.0, *) {
            content.onScrollPhaseChange { _, phase, context in
                if phase == .interacting { following = false }
                if phase == .idle {
                    let g = context.geometry
                    if g.visibleRect.maxY >= g.contentSize.height - 60 { following = true }
                }
            }
        } else {
            content
        }
    }
}

struct MessageRow: View, Equatable {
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
    var onRemember: () -> Void = {}
    var onBranch: () -> Void = {}
    var onFeedback: (String) -> Void = { _ in }
    var font: AppFont = .system

    /// What's shown. The actions always do the same thing for the same message, so they don't count as a change.
    static func == (a: MessageRow, b: MessageRow) -> Bool {
        a.message == b.message && a.card.name == b.card.name && a.persona == b.persona
            && a.isLast == b.isLast && a.busy == b.busy && a.font == b.font
    }

    private var displayText: String {
        message.text
            .replacingOccurrences(of: "{{user}}", with: persona, options: .caseInsensitive)
            .replacingOccurrences(of: "{{char}}", with: card.name, options: .caseInsensitive)
    }

    var body: some View {
        let _ = Probe.hit("Row")
        if message.role == .user {
            let shape = UnevenRoundedRectangle(topLeadingRadius: Theme.bubbleRadius, bottomLeadingRadius: Theme.bubbleRadius,
                                               bottomTrailingRadius: Theme.bubbleRadius, topTrailingRadius: 4, style: .continuous)
            HStack {
                Spacer(minLength: 60)
                Text(RPText.attributed(displayText, actionColor: Theme.action, font: font))
                    .padding(.horizontal, 15)
                    .padding(.vertical, 12)
                    .background(Theme.raised, in: shape)
                    .contentShape(.contextMenuPreview, shape)
                    .contextMenu { menu }
            }
        } else {
            TheirRow(card: card) {
                Text(RPText.attributed(displayText, actionColor: Theme.action, font: font))
                    .lineSpacing(4)
                    .theirBubble()
                    .contentShape(.contextMenuPreview, theirShape)
                    .contextMenu { menu }
                if isLast && !busy {
                    HStack(spacing: 0) {
                        swipeButton("chevron.left", "Previous version") { onSwipe(-1) }
                            .disabled(message.selected == 0)
                            .opacity(message.selected == 0 ? 0.4 : 1)
                        Text("\(message.selected + 1)/\(message.swipes.count)")
                            .font(.footnote.weight(.semibold).monospacedDigit()).foregroundStyle(.secondary)
                            .accessibilityLabel("Version \(message.selected + 1) of \(message.swipes.count)")
                        swipeButton("chevron.right", "Next version") { onSwipe(1) }
                        swipeButton("arrow.clockwise", "Reroll", action: onReroll)
                        Menu { feedbackButtons } label: {
                            Image(systemName: "hand.thumbsdown").font(.subheadline.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Thumbs down")
                    }
                    .padding(.leading, -14) // lines the arrow up with the bubble
                }
            }
            .simultaneousGesture(DragGesture(minimumDistance: 40).onEnded { v in
                guard isLast && !busy, abs(v.translation.width) > abs(v.translation.height) * 2 else { return }
                if v.translation.width < -60 { onSwipe(1) } else if v.translation.width > 60 { onSwipe(-1) }
            })
        }
    }

    private func swipeButton(_ icon: String, _ label: String, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: icon).font(.subheadline.weight(.semibold)).frame(width: 44, height: 44).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(label)
    }

    @ViewBuilder private var feedbackButtons: some View {
        ForEach(["Repeated ending", "Repeated itself", "Out of character", "Wrong person heard it", "Too long", "Too short", "Didn't fit the scene"], id: \.self) { reason in
            Button(reason) { onFeedback(reason) }
        }
    }

    @ViewBuilder private var menu: some View {
        Button { UIPasteboard.general.string = displayText } label: { Label("Copy", systemImage: "doc.on.doc") }
        Button(action: onEdit) { Label("Edit", systemImage: "pencil") }
        if isLast && message.role == .character && !busy {
            Button(action: onReroll) { Label("Reroll", systemImage: "arrow.clockwise") }
            Button(action: onContinue) { Label("Continue this reply", systemImage: "text.append") }
        }
        Button(action: onRemember) { Label("Remember this", systemImage: "pin") }
        if message.role == .character {
            Menu { feedbackButtons } label: { Label("Thumbs down", systemImage: "hand.thumbsdown") }
        }
        if !isLast && !busy {
            Button(action: onBranch) { Label("Branch from here", systemImage: "arrow.triangle.branch") }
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
        .foregroundStyle(Theme.scarlet)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Writing")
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
                .background(Theme.surface, in: RoundedRectangle(cornerRadius: 22, style: .continuous))
                .padding(16)
                .pageBackground()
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
            .pageBackground()
            .navigationTitle("Engine check")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button { UIPasteboard.general.string = report } label: { Image(systemName: "doc.on.doc") }
                        .accessibilityLabel("Copy")
                }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
        .presentationDetents([.medium, .large])
    }
}
