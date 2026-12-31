import Foundation
import Observation
import SwiftUI
import UIKit

/// Runs generation for one character's chat and writes results into the DataStore.
@MainActor @Observable
final class ChatController {
    var streamingText: String? = nil
    var streamingTargetID: UUID? = nil
    var isGenerating = false
    var status: String? = nil
    var errorMessage: String? = nil
    var lastSpeed: Double? = nil
    /// The "--enginechk" report, shown as a sheet.
    var engineReport: String? = nil
    /// True while the model is writing a suggested message for you (not a reply).
    var isSuggesting = false
    /// What's typed but not sent. Kept here because leaving the app locks it and closes the chat.
    @ObservationIgnored var draft = ""

    let characterID: UUID
    private let store: DataStore
    private let models: ModelManager
    @ObservationIgnored private var cancelToken: CancelToken?
    /// First history message still sent to the model. Moves forward only when the chat outgrows the context,
    /// so the start of the prompt stays the same between turns and the model doesn't re-read everything.
    @ObservationIgnored private var historyStart = 0

    private struct LoadedConfig: Equatable { var path: String; var ctx: Int; var gpu: Bool; var threads: Int; var compact: Bool }
    private static var loaded: LoadedConfig?
    /// A load in progress, so two callers never load the same model twice.
    private static var loading: (config: LoadedConfig, task: Task<Void, Error>)?
    @ObservationIgnored private var prewarming = false
    /// The chat window (`historyStart`) was worked out by a real reply in this session.
    @ObservationIgnored private var windowKnown = false

    /// One controller per character, kept alive so a reply in progress survives the screen being rebuilt
    /// (for example when the calculator lock closes the chats).
    private static var controllers: [UUID: ChatController] = [:]

    static func shared(for id: UUID, store: DataStore, models: ModelManager) -> ChatController {
        if let c = controllers[id] { return c }
        let c = ChatController(characterID: id, store: store, models: models)
        controllers[id] = c
        return c
    }

    enum Mode { case reply, reroll, continueLast }

    /// Set when a reply was cut off by leaving the app; it's picked up again when the app is back.
    @ObservationIgnored private var resumeMode: Mode? = nil
    @ObservationIgnored private var autoResumes = 0
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid
    @ObservationIgnored private var observers: [NSObjectProtocol] = []

    private init(characterID: UUID, store: DataStore, models: ModelManager) {
        self.characterID = characterID
        self.store = store
        self.models = models
        let nc = NotificationCenter.default
        observers.append(nc.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.appDidEnterBackground() }
        })
        observers.append(nc.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.resumeIfNeeded() }
        })
    }

    // MARK: Leaving and returning to the app

    /// iOS doesn't let apps use the GPU in the background, so stop cleanly and keep what was written.
    private func appDidEnterBackground() {
        guard isGenerating else { return }
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.endBackgroundTask() }
        }
        cancelToken?.interrupt()
    }

    private func endBackgroundTask() {
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }

    private func resumeIfNeeded() {
        guard !isGenerating, let mode = resumeMode,
              UIApplication.shared.applicationState == .active else { return }
        resumeMode = nil
        run(mode)
    }

    // MARK: Public actions

    func send(_ text: String) {
        guard !isGenerating, let card = store.character(characterID) else { return }
        var chat = store.chat(for: card)
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if EngineCheck.isCommand(trimmed) {
            status = "Checking engines…"
            Task {
                engineReport = await EngineCheck.run(card: card, chat: chat, store: store, models: models)
                status = nil
            }
            return
        }
        if !trimmed.isEmpty {
            chat.messages.append(ChatMessage(role: .user, text: trimmed))
            store.updateChat(chat)
        }
        run(.reply)
    }

    func reroll() {
        guard !isGenerating, let card = store.character(characterID),
              store.chat(for: card).messages.last?.role == .character else { return }
        run(.reroll)
    }

    func continueLast() {
        guard !isGenerating, let card = store.character(characterID),
              store.chat(for: card).messages.last?.role == .character else { return }
        run(.continueLast)
    }

    func stop() {
        resumeMode = nil
        cancelToken?.cancel()
    }

    static func unloadModel() async {
        await LlamaEngine.shared.unload()
        loaded = nil
    }

    // MARK: Suggest a reply

    /// Has the model write your next message (what you say or do), and hands it back to put in the text box.
    func suggestReply(_ deliver: @escaping (String) -> Void) {
        guard !isGenerating, let card = store.character(characterID) else { return }
        let cancel = CancelToken()
        cancelToken = cancel
        isGenerating = true
        isSuggesting = true
        errorMessage = nil
        Task {
            defer {
                self.isGenerating = false
                self.isSuggesting = false
                self.status = nil
            }
            do {
                let engine = try await activeEngine()
                status = nil
                let chat = store.chat(for: card)
                let settings = store.settings
                let preset = settings.preset(chat.presetID ?? card.presetID)
                let kind = engine.templateKind(override: settings.generation.templateOverride)
                var builder = PromptBuilder(card: card, persona: settings.persona, preset: preset,
                                            chatNote: chat.authorsNote, kind: kind, anchorCharacter: false)
                builder.nsfw = settings.nsfw
                let sent = await fitHistory(chat.messages, builder: builder, prefill: "",
                                            maxTokens: 120, settings: settings.generation, engine: engine)
                var msgs = await builder.build(history: sent, includeNote: false)
                if !msgs.isEmpty { msgs[0].content = msgs[0].content.replacingOccurrences(of: "<|think|>\n", with: "") } // no thought: 100 tokens
                let ask = builder.macros("Now write {{user}}'s next message in this roleplay, in first person as {{user}} (not {{char}}): what {{user}} says, and any actions in *asterisks*. Keep it short, 1–2 sentences, and fitting the scene. Write only {{user}}'s message, nothing else.")
                if kind == .chatml || kind == .llama3 {
                    msgs.append(PromptMessage(role: "system", content: ask))
                } else if msgs.last?.role == "user" {
                    msgs[msgs.count - 1].content += "\n\n[" + ask + "]"
                } else {
                    msgs.append(PromptMessage(role: "user", content: "[" + ask + "]"))
                }
                var params = GenParams()
                params.maxTokens = 100
                params.temperature = preset.temperature
                params.minP = settings.generation.minP
                params.topP = settings.generation.topP
                params.topK = settings.generation.topK
                params.repeatPenalty = settings.generation.repeatPenalty
                params.repeatLastN = settings.generation.repeatLastN
                params.stopStrings = ["\n\(card.name):", "\n\n"] + builder.autoStops.filter { !$0.contains(settings.persona.name) }
                let result = try await engine.generate(messages: msgs, templateOverride: settings.generation.templateOverride,
                                                       prefill: "", params: params, cancel: cancel) { _ in }
                var text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                for prefix in ["\(settings.persona.name):", "{{user}}:"] where text.hasPrefix(prefix) {
                    text = String(text.dropFirst(prefix.count)).trimmingCharacters(in: .whitespaces)
                }
                text = TextUtil.trimIncomplete(text)
                if !text.isEmpty { deliver(text) }
            } catch {
                if UIApplication.shared.applicationState == .active { errorMessage = error.localizedDescription }
            }
        }
    }

    // MARK: Generation

    private func run(_ mode: Mode) {
        guard let card = store.character(characterID) else { return }
        let cancel = CancelToken()
        cancelToken = cancel
        isGenerating = true
        errorMessage = nil
        UIApplication.shared.isIdleTimerDisabled = true // keep the screen on while it writes

        Task {
            defer {
                UIApplication.shared.isIdleTimerDisabled = false
                self.isGenerating = false
                self.status = nil
                self.streamingText = nil
                self.streamingTargetID = nil
                self.endBackgroundTask()
                // If the reply was cut off and we're already back on screen, carry on right away.
                if self.resumeMode != nil {
                    DispatchQueue.main.async { self.resumeIfNeeded() }
                } else {
                    DispatchQueue.main.async { self.prewarm() } // ready the next reply while you read this one
                }
            }
            do {
                MemoryKeeper.shared.pause(card.id) // the background memory pass waits for your message
                let engine = try await activeEngine()
                var chat = store.chat(for: card)
                let settings = store.settings
                let preset = settings.preset(chat.presetID ?? card.presetID, model: (engine as? RemoteEngine)?.currentModel ?? "")
                let kind = engine.templateKind(override: settings.generation.templateOverride)
                var builder = PromptBuilder(card: card, persona: settings.persona, preset: preset,
                                            chatNote: chat.authorsNote, kind: kind,
                                            anchorCharacter: settings.generation.characterAnchor)
                builder.nsfw = settings.nsfw
                builder.pace = chat.pace ?? ""
                if StylePreset.isBig(preset.systemPrompt) {
                    // The greeting this chat actually started with: the full prompt judges {{char}} by it.
                    builder.opening = chat.messages.first(where: { $0.role == .character })?.text ?? card.firstMessage
                }

                let answering = chat.messages.last?.id
                // Work out which messages go in, and where the reply lands.
                var history = chat.messages
                var prefill = ""
                let targetID: UUID
                switch mode {
                case .reply:
                    let placeholder = ChatMessage(role: .character, text: "")
                    targetID = placeholder.id
                case .reroll:
                    targetID = history.removeLast().id
                case .continueLast:
                    let last = history.removeLast()
                    targetID = last.id
                    prefill = builder.macros(last.text)
                }
                let full = StylePreset.isBig(preset.systemPrompt) && mode != .continueLast
                streamingTargetID = targetID
                streamingText = mode == .continueLast ? prefill : ""

                status = "Reading chat…"
                var limit: Int?
                var mem: ChatMemory?
                if settings.generation.memory {
                    let m = MemoryKeeper.shared.memory(for: chat)
                    mem = m
                    builder.summary = m.summary
                    builder.facts = m.promptFacts
                    // Positions and mood only if worked out after their latest reply: replying before the tracker
                    // finishes left a scene from several turns ago, given to the model as where everyone is now.
                    // The relationship changes slowly, so an older one is still right.
                    if let after = m.sceneAfter, history.contains(where: { $0.id == after }) {
                        builder.bond = m.bond ?? ""
                        if after == history.last(where: { $0.role == .character })?.id {
                            builder.scene = m.scene ?? ""
                            builder.mood = m.mood ?? ""
                            builder.others = m.others ?? ""
                        }
                    }
                    builder.remember(m.people ?? [], history: history)
                    // Room for ~6,000 tokens of recent chat on top of the fixed parts (plus ~700 for recalled messages).
                    let fixed = await engine.countTokens(messages: await builder.build(history: []), addAssistant: true,
                                                         templateOverride: settings.generation.templateOverride, suffix: prefill) ?? 0
                    limit = Memory.promptLimit(contextSize: settings.generation.contextSize,
                                               maxTokens: preset.maxTokens, fixedTokens: fixed + 700)
                }
                let sent = await fitHistory(history, builder: builder, prefill: prefill, maxTokens: preset.maxTokens,
                                            settings: settings.generation, engine: engine, limit: limit)
                // The 4 older messages (outside what the model reads) closest in meaning to the latest user message.
                if let mem, sent.count < history.count,
                   let query = history.last(where: { $0.role == .user })?.text,
                   let q = try? await Embeddings.embed([query], store: store).first {
                    let older = Array(history.prefix(history.count - sent.count))
                    builder.memories = Memory.recall(query: q, from: older, memory: mem).map {
                        "\($0.role == .user ? "{{user}}" : "{{char}}"): \($0.text.count > 500 ? String($0.text.prefix(500)) + "…" : $0.text)"
                    }
                }

                var params = GenParams()
                params.maxTokens = preset.maxTokens
                params.temperature = preset.temperature
                if StylePreset.isBig(preset.systemPrompt) { params.xtcProbability = 0.5 }
                // The samplers the roleplay tunes' authors recommend.
                let pcModel = (engine as? RemoteEngine)?.currentModel.lowercased() ?? ""
                let tuned = pcModel.contains("styletune") || pcModel.contains("melody") || pcModel.contains("rpbizkit") || pcModel.contains("irrlicht")
                if pcModel.contains("styletune") { params.temperature = 1.0 }
                if pcModel.contains("melody") { params.temperature = 0.8 }
                params.topK = settings.generation.topK
                params.topP = pcModel.contains("melody") ? 0.95 : settings.generation.topP
                params.minP = pcModel.contains("styletune") ? 0.10 : pcModel.contains("melody") ? 0.03 : settings.generation.minP
                if tuned { params.xtcProbability = 0 } // their own recommended settings, without extra randomness
                params.repeatPenalty = settings.generation.repeatPenalty
                params.repeatLastN = settings.generation.repeatLastN
                params.dryMultiplier = settings.generation.dryMultiplier
                params.dryBase = settings.generation.dryBase
                params.dryAllowedLength = settings.generation.dryAllowedLength
                // Gemma writes odd words when pushed off repeated ones; DRY still stops copied phrases.
                if preset.systemPrompt == StylePreset.gemmaPrompt { params.repeatPenalty = 1 }
                // Neither lists its own; these are RPBizkit's parent model's (Kitchoon V3.1).
                if pcModel.contains("rpbizkit") || pcModel.contains("irrlicht") {
                    params.temperature = 0.85; params.minP = 0.05; params.repeatPenalty = 1
                }
                if preset.systemPrompt == StylePreset.gemmaPrompt { params.maxTokens += 260 } // room for the hidden thought
                params.stopStrings = (settings.generation.stopStrings.map(builder.macros) + builder.autoStops)
                    .filter { !$0.isEmpty }

                let stream = settings.generation.streamText
                let result = try await engine.generate(
                    messages: await builder.build(history: sent),
                    templateOverride: settings.generation.templateOverride,
                    prefill: prefill,
                    params: params,
                    cancel: cancel
                ) { [weak self] text in
                    Task { @MainActor in
                        guard let self else { return }
                        let shown = TextUtil.stripNotes(TextUtil.stripThink(text), streaming: true)
                        let now: String? = shown.isEmpty && text.hasPrefix("<|channel>") ? "Thinking…" : nil
                        if self.status != now { self.status = now }
                        guard stream else { return }
                        if self.streamingText != shown { self.streamingText = shown }
                    }
                }
                status = nil

                let interrupted = result.reason == .interrupted || result.reason == .decodeError
                if result.reason == .decodeError {
                    // Limit automatic retries so a real GPU fault can't loop forever.
                    // (Leaving the app on purpose doesn't count.)
                    autoResumes += 1
                    if autoResumes > 3 {
                        autoResumes = 0
                        errorMessage = "The reply kept getting interrupted. Tap the arrow to try again."
                        return
                    }
                } else if !interrupted {
                    autoResumes = 0
                }
                let trim = preset.trimIncomplete && result.reason == .maxTokens
                var reply: String
                if mode == .continueLast {
                    reply = prefill + result.text
                    reply = reply.trimmingCharacters(in: .whitespacesAndNewlines)
                    if trim { reply = TextUtil.trimIncomplete(reply) }
                    reply = builder.tidy(reply)
                } else {
                    reply = builder.clean(result.text, trim: trim)
                }
                if preset.id == StylePreset.chaiID && preset.systemPrompt != StylePreset.gemmaPrompt && !interrupted { reply = TextUtil.dropClosingQuestion(reply) }
                // Qwen 35B Chai replies are 2 paragraphs at most, even if the model writes more.
                // Gemma gets 3: its replies end on a third paragraph, a short action.
                if full && !interrupted {
                    reply = reply.components(separatedBy: "\n\n").filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }
                        .prefix(preset.systemPrompt == StylePreset.gemmaPrompt ? 3 : 2).joined(separator: "\n\n")
                }
                // Keep whatever was written before the interruption, then continue it later.
                if interrupted {
                    resumeMode = reply.isEmpty ? mode : .continueLast
                }
                if result.tokens > 0 { lastSpeed = result.tokensPerSecond }

                // Re-read the chat in case it changed while generating.
                chat = store.chat(for: card)
                // "New chat" (or deleting that message) meanwhile: this reply belongs to the old chat.
                if let answering, !chat.messages.contains(where: { $0.id == answering }) { resumeMode = nil; return }
                if reply.isEmpty {
                    if result.reason != .cancelled && !interrupted {
                        errorMessage = "The model returned an empty reply. Try rerolling, or check the chat template in Settings."
                    }
                    return
                }
                switch mode {
                case .reply:
                    var msg = ChatMessage(role: .character, text: reply)
                    msg.id = targetID
                    chat.messages.append(msg)
                case .reroll:
                    if let i = chat.messages.firstIndex(where: { $0.id == targetID }) {
                        chat.messages[i].swipes.append(reply)
                        chat.messages[i].selected = chat.messages[i].swipes.count - 1
                    }
                case .continueLast:
                    if let i = chat.messages.firstIndex(where: { $0.id == targetID }) {
                        chat.messages[i].text = reply
                    }
                }
                store.updateChat(chat)
                if !interrupted { MemoryKeeper.shared.afterReply(card: card, store: store, models: models) }
                if !interrupted && settings.generation.hapticOnReply {
                    UINotificationFeedbackGenerator().notificationOccurred(.success)
                }
            } catch {
                if UIApplication.shared.applicationState != .active || cancel.wasInterrupted {
                    // Failed while the app was away (GPU paused). Try again when it's back.
                    resumeMode = mode
                } else {
                    errorMessage = error.localizedDescription
                }
            }
        }
    }

    private func activeEngine() async throws -> ChatEngine {
        try await ChatController.activeEngine(store: store, models: models) { [weak self] name in
            self?.status = "Loading \(name)…"
        }
    }

    /// With Computer mode on, only the computer's model is used: the phone never loads or runs one
    /// (a loaded one is freed), and chats wait if the computer can't be reached. Otherwise the phone's model.
    static func activeEngine(store: DataStore, models: ModelManager,
                             onLoading: (String) -> Void = { _ in }) async throws -> ChatEngine {
        let link = store.settings.computer
        if link.enabled {
            if LlamaEngine.shared.loadedPath != nil || loading != nil { await unloadModel() }
            guard link.baseURL != nil else { throw RemoteError.unreachable }
            try await RemoteEngine.shared.connect(link)
            return RemoteEngine.shared
        }
        try await ensureModel(store: store, models: models, onLoading: onLoading)
        return LlamaEngine.shared
    }

    /// Loads the selected model if it isn't loaded yet. Safe to call from several places at once.
    static func ensureModel(store: DataStore, models: ModelManager, onLoading: (String) -> Void = { _ in }) async throws {
        let g = store.settings.generation
        guard let url = models.url(for: store.settings.selectedModelFile) else { throw EngineError.noModel }
        let want = LoadedConfig(path: url.path, ctx: g.contextSize, gpu: g.useGPU, threads: g.threads, compact: g.compactCache)
        if loaded == want && LlamaEngine.shared.loadedPath == url.path { return }
        if let current = loading, current.config == want {
            onLoading(url.deletingPathExtension().lastPathComponent)
            try await current.task.value
            return
        }
        onLoading(url.deletingPathExtension().lastPathComponent)
        loaded = nil
        let task = Task {
            try await LlamaEngine.shared.load(path: url.path, contextSize: g.contextSize, useGPU: g.useGPU,
                                              threads: g.threads, compactCache: g.compactCache)
        }
        loading = (want, task)
        do {
            try await task.value
            loaded = want
            if loading?.config == want { loading = nil }
        } catch {
            if loading?.config == want { loading = nil }
            throw error
        }
    }

    /// Loads the model in the background as soon as the chats are opened, so the first message is quick.
    static func preload(store: DataStore, models: ModelManager) {
        Task { _ = try? await activeEngine(store: store, models: models) }
    }

    /// Reads this chat into the model while you're typing, so sending only has to read your new message.
    /// In Computer mode this runs on the PC, never the phone.
    func prewarm() {
        guard !isGenerating, !prewarming, resumeMode == nil,
              UIApplication.shared.applicationState == .active,
              let card = store.character(characterID) else { return }
        prewarming = true
        Task {
            defer { self.prewarming = false }
            do {
                try await Task.sleep(nanoseconds: 500_000_000) // let the page or keyboard finish sliding in first
                await MemoryKeeper.shared.warm(characterID)
                let engine = try await activeEngine()
                if !isGenerating { status = nil }
                guard !isGenerating, let chat = store.chats[characterID] else { return }
                let settings = store.settings
                let remote = engine as? RemoteEngine
                let preset = settings.preset(chat.presetID ?? card.presetID, model: remote?.currentModel ?? "")
                var builder = PromptBuilder(card: card, persona: settings.persona, preset: preset, chatNote: chat.authorsNote,
                                            kind: engine.templateKind(override: settings.generation.templateOverride))
                builder.nsfw = settings.nsfw
                if StylePreset.isBig(preset.systemPrompt) {
                    builder.opening = chat.messages.first(where: { $0.role == .character })?.text ?? card.firstMessage
                }
                let sent: [ChatMessage]
                if remote != nil {
                    // Qwen 3.5/3.6 on the PC can only pick up from a snapshot near the end of a prompt it has read.
                    // Reading exactly the start the next reply will share (same window, no memory or style note)
                    // leaves a snapshot there, so sending only reads your new message. Measured: 41 tokens, not the chat.
                    guard windowKnown, chat.messages.last?.role == .character else { return }
                    sent = Array(chat.messages[min(historyStart, chat.messages.count)...])
                    if builder.compact && settings.generation.memory {
                        let m = MemoryKeeper.shared.memory(for: chat)
                        builder.summary = m.summary
                        builder.facts = m.promptFacts
                    }
                } else {
                    sent = await fitHistory(chat.messages, builder: builder, prefill: "",
                                            maxTokens: preset.maxTokens, settings: settings.generation, engine: engine)
                }
                guard !isGenerating else { return }
                try await engine.prefill(messages: await builder.build(history: sent, includeNote: false),
                                                     templateOverride: settings.generation.templateOverride)
            } catch {
                // Not important: the reply will just read the whole chat when you send.
            }
        }
    }

    /// Drops the oldest messages until the prompt fits, keeping room for the reply.
    private func fitHistory(_ history: [ChatMessage], builder: PromptBuilder, prefill: String,
                            maxTokens: Int, settings: GenerationSettings, engine: ChatEngine,
                            limit: Int? = nil) async -> [ChatMessage] {
        let budget = limit ?? max(256, settings.contextSize - maxTokens - 64)
        if historyStart >= history.count { historyStart = max(0, history.count - 1) }
        var start = historyStart
        func slice(_ s: Int) -> [ChatMessage] { Array(history[min(s, history.count)...]) }

        guard var n = await engine.countTokens(messages: await builder.build(history: slice(start)),
                                                addAssistant: true,
                                                templateOverride: settings.templateOverride,
                                                suffix: prefill)
        else { return slice(start) }

        // Allow earlier messages back in if a shorter preset freed up room.
        while start > 0, n < budget * 6 / 10 {
            let tryStart = start - 1
            guard let m = await engine.countTokens(messages: await builder.build(history: slice(tryStart)),
                                                   addAssistant: true, templateOverride: settings.templateOverride,
                                                   suffix: prefill), m <= budget else { break }
            start = tryStart; n = m
        }
        if n > budget {
            // Trim down to ~75% of the budget so the next several turns reuse the same prompt start.
            let target = budget * 3 / 4
            while n > target && start < history.count - 1 {
                start += 1
                guard let m = await engine.countTokens(messages: await builder.build(history: slice(start)),
                                                       addAssistant: true, templateOverride: settings.templateOverride,
                                                       suffix: prefill) else { break }
                n = m
            }
        }
        historyStart = start
        windowKnown = true
        return slice(start)
    }
}
