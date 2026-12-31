import Foundation
import llama

/// Errors the engine can report to the UI.
enum EngineError: LocalizedError {
    case modelLoadFailed(String)
    case contextFailed
    case noModel
    case templateFailed
    case promptTooLong(Int, Int)
    case decodeFailed(Int32)

    var errorDescription: String? {
        switch self {
        case .modelLoadFailed(let name): return "Couldn't load \(name). The file may be damaged or too big for this phone's memory."
        case .contextFailed: return "Couldn't create the model context. Try a smaller context size."
        case .noModel: return "No model loaded. Pick one in the Models tab."
        case .templateFailed: return "Couldn't format the chat for this model."
        case .promptTooLong(let n, let max): return "The prompt (\(n) tokens) doesn't fit the context (\(max)). Shorten the character or raise context size."
        case .decodeFailed(let code): return "The model failed while thinking (code \(code)). Try a smaller context size."
        }
    }
}

/// Sampling and stopping settings for one generation.
struct GenParams {
    var maxTokens: Int = 200
    var temperature: Double = 0.9
    var topK: Int = 0
    var topP: Double = 1.0
    var minP: Double = 0.05
    var repeatPenalty: Double = 1.08
    var repeatLastN: Int = 256
    var dryMultiplier: Double = 0.8
    var dryBase: Double = 1.75
    var dryAllowedLength: Int = 2
    /// XTC: sometimes skips the most predictable word choices (PC only; 0 = off).
    var xtcProbability: Double = 0
    var stopStrings: [String] = []
    var seed: UInt32 = UInt32.random(in: 0..<UInt32.max)
}

enum FinishReason {
    case endOfTurn, stopString, maxTokens, contextFull, cancelled
    /// Stopped because the app left the screen (iOS pauses GPU work), so it can be resumed.
    case interrupted
    /// The GPU refused work mid-reply (usually because the app went to the background).
    case decodeError
}

struct GenResult {
    var text: String
    var reason: FinishReason
    var tokens: Int
    var tokensPerSecond: Double
}

/// Thread-safe cancel flag shared between the UI and the generation loop.
final class CancelToken: @unchecked Sendable {
    private let lock = NSLock()
    private var flag = false
    private var interruptedFlag = false
    var isCancelled: Bool { lock.lock(); defer { lock.unlock() }; return flag }
    var wasInterrupted: Bool { lock.lock(); defer { lock.unlock() }; return interruptedFlag }
    func cancel() { lock.lock(); flag = true; lock.unlock() }
    /// Stop because the app is leaving the screen; the reply will be resumed later.
    func interrupt() { lock.lock(); flag = true; interruptedFlag = true; lock.unlock() }
}

/// Wraps the llama.cpp C API. All llama calls run on one serial queue.
final class LlamaEngine: @unchecked Sendable {
    static let shared = LlamaEngine()

    private let queue = DispatchQueue(label: "ember.llama", qos: .userInitiated)
    private var model: OpaquePointer?
    private var ctx: OpaquePointer?
    private var vocab: OpaquePointer?
    private var batch: OpaquePointer?
    /// Tokens currently held in the KV cache (sequence 0), used to skip re-reading the shared prefix.
    private var cachedTokens: [llama_token] = []
    private var builtInTemplate: String? {
        get { infoLock.lock(); defer { infoLock.unlock() }; return _builtInTemplate }
        set { infoLock.lock(); _builtInTemplate = newValue; infoLock.unlock() }
    }
    private var _builtInTemplate: String?
    private let infoLock = NSLock()
    private static var backendReady = false

    private(set) var loadedPath: String? {
        get { infoLock.lock(); defer { infoLock.unlock() }; return _loadedPath }
        set { infoLock.lock(); _loadedPath = newValue; infoLock.unlock() }
    }
    private var _loadedPath: String?

    // MARK: Loading

    func load(path: String, contextSize: Int, useGPU: Bool, threads: Int, compactCache: Bool = true) async throws {
        try await onQueue {
            self.unloadLocked()
            if !LlamaEngine.backendReady {
                llama_backend_init()
                LlamaEngine.backendReady = true
            }
            var mp = llama_model_default_params()
            mp.n_gpu_layers = useGPU ? 999 : 0
            guard let m = llama_model_load_from_file(path, mp) else {
                throw EngineError.modelLoadFailed((path as NSString).lastPathComponent)
            }
            var cp = llama_context_default_params()
            cp.n_ctx = UInt32(contextSize)
            cp.n_batch = 512
            cp.n_ubatch = 512
            let t = threads > 0 ? threads : max(1, min(6, ProcessInfo.processInfo.activeProcessorCount - 2))
            cp.n_threads = Int32(t)
            cp.n_threads_batch = Int32(t)
            // Flash attention lets Metal read the chat faster; an 8-bit KV cache halves its memory
            // and bandwidth with no noticeable quality loss.
            cp.flash_attn_type = LLAMA_FLASH_ATTN_TYPE_AUTO
            if compactCache {
                cp.type_k = GGML_TYPE_Q8_0
                cp.type_v = GGML_TYPE_Q8_0
            }
            guard let c = llama_init_from_model(m, cp) else {
                llama_model_free(m)
                throw EngineError.contextFailed
            }
            self.model = m
            self.ctx = c
            self.vocab = llama_model_get_vocab(m)
            self.batch = llama_batch_ext_init(c)
            if let t = llama_model_chat_template(m, nil) {
                self.builtInTemplate = String(cString: t)
            } else {
                self.builtInTemplate = nil
            }
            self.cachedTokens = []
            self.loadedPath = path
        }
    }

    func unload() async {
        try? await onQueue { self.unloadLocked() }
    }

    private func unloadLocked() {
        if let b = batch { llama_batch_ext_free(b) }
        if let c = ctx { llama_free(c) }
        if let m = model { llama_model_free(m) }
        batch = nil; ctx = nil; model = nil; vocab = nil
        cachedTokens = []
        builtInTemplate = nil
        loadedPath = nil
    }

    // MARK: Prompt helpers (call on queue)

    /// Formats messages with the model's chat template (or an override name such as "chatml" or "llama3").
    private func applyTemplate(_ messages: [PromptMessage], addAssistant: Bool, override: String?) -> String? {
        var candidates: [String] = []
        if let o = override, !o.isEmpty { candidates.append(o) }
        if let b = builtInTemplate { candidates.append(b) }
        return LlamaEngine.format(messages, addAssistant: addAssistant, templates: candidates)
    }

    /// Formats messages with the first template that works (a template's text, or a name like "chatml"), else ChatML.
    static func format(_ messages: [PromptMessage], addAssistant: Bool, templates: [String]) -> String? {
        if templates.contains(where: { $0.contains("<|turn>") }) { return gemma4(messages, addAssistant: addAssistant) }
        let candidates = templates + ["chatml"]
        let roles = messages.map { strdup($0.role)! }
        let contents = messages.map { strdup($0.content)! }
        defer {
            roles.forEach { free($0) }
            contents.forEach { free($0) }
        }
        var chat: [llama_chat_message] = zip(roles, contents).map {
            llama_chat_message(role: UnsafePointer($0.0), content: UnsafePointer($0.1))
        }
        let totalChars = messages.reduce(0) { $0 + $1.content.utf8.count + $1.role.utf8.count }
        for tmpl in candidates {
            var size = totalChars * 2 + 1024
            var buf = [CChar](repeating: 0, count: size)
            var n = llama_chat_apply_template(tmpl, &chat, chat.count, addAssistant, &buf, Int32(size))
            if n < 0 { continue }
            if Int(n) > size {
                size = Int(n) + 1
                buf = [CChar](repeating: 0, count: size)
                n = llama_chat_apply_template(tmpl, &chat, chat.count, addAssistant, &buf, Int32(size))
                if n < 0 { continue }
            }
            let bytes = buf[0..<Int(n)].map { UInt8(bitPattern: $0) }
            return String(decoding: bytes, as: UTF8.self)
        }
        return nil
    }

    /// Which family of template is in use, so the prompt builder can place notes safely.
    func templateKind(override: String?) -> TemplateKind {
        LlamaEngine.kind(of: override?.isEmpty == false ? override! : (builtInTemplate ?? "chatml"))
    }

    /// Gemma 4's turn format, which llama.cpp's built-in template list doesn't know (it would fall back to ChatML).
    /// Thinking off: the reply starts after an empty thought channel, as the model's own template does.
    /// Thinking on (the system message asks with <|think|>): the thought is opened for the model, because this
    /// tune otherwise closes it at once and writes its thinking into the reply.
    /// No <bos>: the server adds it when it reads the prompt.
    static let thoughtOpen = "<|channel>thought\nWhere:"
    static func gemma4(_ messages: [PromptMessage], addAssistant: Bool) -> String {
        var out = ""
        for m in messages {
            let role = m.role == "assistant" ? "model" : m.role
            out += "<|turn>\(role)\n" + m.content.trimmingCharacters(in: .whitespacesAndNewlines) + "<turn|>\n"
        }
        if addAssistant {
            let thinks = messages.first?.content.hasPrefix("<|think|>") == true
            out += "<|turn>model\n" + (thinks ? thoughtOpen : "<|channel>thought\n<channel|>")
        }
        return out
    }

    static func kind(of template: String) -> TemplateKind {
        let t = template.lowercased()
        if t.contains("<|im_start|>") || t == "chatml" { return .chatml }
        if t.contains("<|start_header_id|>") || t == "llama3" { return .llama3 }
        if t.contains("[inst]") || t.hasPrefix("mistral") { return .mistral }
        if t.contains("<start_of_turn>") || t == "gemma" { return .gemma }
        return .other
    }

    private func tokenize(_ text: String, addSpecial: Bool) -> [llama_token] {
        guard let vocab else { return [] }
        let cstr = Array(text.utf8CString)
        let len = Int32(cstr.count - 1)
        var cap = Int(len) + 16
        var toks = [llama_token](repeating: 0, count: cap)
        var n = llama_tokenize(vocab, cstr, len, &toks, Int32(cap), addSpecial, true)
        if n < 0 && n != Int32.min {
            cap = Int(-n)
            toks = [llama_token](repeating: 0, count: cap)
            n = llama_tokenize(vocab, cstr, len, &toks, Int32(cap), addSpecial, true)
        }
        return n > 0 ? Array(toks.prefix(Int(n))) : []
    }

    private func piece(_ token: llama_token) -> [UInt8] {
        guard let vocab else { return [] }
        var buf = [CChar](repeating: 0, count: 32)
        var n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
        if n < 0 {
            buf = [CChar](repeating: 0, count: Int(-n))
            n = llama_token_to_piece(vocab, token, &buf, Int32(buf.count), 0, false)
        }
        return n > 0 ? buf.prefix(Int(n)).map { UInt8(bitPattern: $0) } : []
    }

    @discardableResult
    private func batchAdd(_ token: llama_token, pos: Int, logits: Bool) -> Int32 {
        guard let batch else { return -1 }
        let idx = llama_batch_ext_add_token(batch, 0, token)
        if idx < 0 { return idx }
        var p = llama_pos(pos)
        llama_batch_ext_set_pos(batch, idx, &p)
        llama_batch_ext_set_output_logits(batch, idx, logits)
        return idx
    }

    /// Counts tokens for a formatted prompt (used to trim history to fit the context).
    func countTokens(messages: [PromptMessage], addAssistant: Bool, templateOverride: String?, suffix: String) async -> Int? {
        let result: Int?? = try? await onQueue { () -> Int? in
            guard self.ctx != nil,
                  let text = self.applyTemplate(messages, addAssistant: addAssistant, override: templateOverride)
            else { return nil }
            return self.tokenize(text + suffix, addSpecial: true).count
        }
        return result ?? nil
    }

    /// Makes the KV cache hold `tokens`, re-reading only the part that changed since last time.
    /// Returns false if cancelled. Call on the queue.
    private func evalPrompt(_ tokens: [llama_token], needLogits: Bool, cancel: CancelToken?) throws -> Bool {
        guard let ctx else { throw EngineError.noModel }
        var common = 0
        let limit = min(cachedTokens.count, tokens.count)
        while common < limit && cachedTokens[common] == tokens[common] { common += 1 }
        if common >= tokens.count {
            if !needLogits && cachedTokens.count == tokens.count { return true } // already read
            common = tokens.count - 1 // re-read the last token to get fresh logits
        }
        let mem = llama_get_memory(ctx)
        if !llama_memory_seq_rm(mem, 0, llama_pos(common), -1) {
            llama_memory_clear(mem, true)
            common = 0
        }
        cachedTokens = Array(tokens.prefix(common))

        let nBatch = Int(llama_n_batch(ctx))
        var i = common
        while i < tokens.count {
            if cancel?.isCancelled == true { return false }
            llama_batch_ext_clear(batch)
            let end = min(i + nBatch, tokens.count)
            for j in i..<end { batchAdd(tokens[j], pos: j, logits: j == tokens.count - 1) }
            let r = llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch)
            if r != 0 {
                llama_memory_clear(mem, true)
                cachedTokens = []
                throw EngineError.decodeFailed(r)
            }
            cachedTokens.append(contentsOf: tokens[i..<end])
            i = end
        }
        return true
    }

    /// Reads a chat into the model ahead of time (no reply), so the next message only has to read what's new.
    func prefill(messages: [PromptMessage], templateOverride: String?) async throws {
        try await onQueue {
            guard let ctx = self.ctx,
                  let text = self.applyTemplate(messages, addAssistant: false, override: templateOverride) else { return }
            let tokens = self.tokenize(text, addSpecial: true)
            guard !tokens.isEmpty, tokens.count + 8 < Int(llama_n_ctx(ctx)) else { return }
            _ = try self.evalPrompt(tokens, needLogits: false, cancel: nil)
        }
    }

    // MARK: Generation

    /// Generates a reply. `update` receives the visible text so far (on the engine queue).
    func generate(messages: [PromptMessage],
                  templateOverride: String?,
                  prefill: String,
                  params: GenParams,
                  cancel: CancelToken,
                  update: @escaping (String) -> Void) async throws -> GenResult {
        try await onQueue {
            guard let ctx = self.ctx, let vocab = self.vocab else { throw EngineError.noModel }
            guard let formatted = self.applyTemplate(messages, addAssistant: true, override: templateOverride) else {
                throw EngineError.templateFailed
            }
            let tokens = self.tokenize(formatted + prefill, addSpecial: true)
            if tokens.isEmpty { throw EngineError.templateFailed }
            let nCtx = Int(llama_n_ctx(ctx))
            if tokens.count + 8 >= nCtx { throw EngineError.promptTooLong(tokens.count, nCtx) }

            if !(try self.evalPrompt(tokens, needLogits: true, cancel: cancel)) {
                return GenResult(text: "", reason: cancel.wasInterrupted ? .interrupted : .cancelled,
                                 tokens: 0, tokensPerSecond: 0)
            }
            let mem = llama_get_memory(ctx)

            // Build the sampler chain.
            let chain = llama_sampler_chain_init(llama_sampler_chain_default_params())!
            defer { llama_sampler_free(chain) }
            if params.repeatPenalty != 1.0 && params.repeatLastN != 0 {
                llama_sampler_chain_add(chain, llama_sampler_init_penalties(
                    llama_vocab_n_tokens(vocab), Int32(params.repeatLastN), Float(params.repeatPenalty), 0, 0))
            }
            if params.dryMultiplier > 0 {
                let breakerStrings: [String] = ["\n", ":", "\"", "*"]
                let breakers: [UnsafeMutablePointer<CChar>] = breakerStrings.map { strdup($0)! }
                var ptrs: [UnsafePointer<CChar>?] = breakers.map { UnsafePointer($0) }
                let dry = llama_sampler_init_dry(vocab, Float(params.dryMultiplier), Float(params.dryBase),
                                                 Int32(params.dryAllowedLength), Int32(max(params.repeatLastN, 512)),
                                                 &ptrs, ptrs.count)
                breakers.forEach { free($0) }
                if let dry { llama_sampler_chain_add(chain, dry) }
            }
            if params.temperature <= 0.01 {
                llama_sampler_chain_add(chain, llama_sampler_init_greedy())
            } else {
                if params.topK > 0 { llama_sampler_chain_add(chain, llama_sampler_init_top_k(Int32(params.topK))) }
                if params.topP < 1.0 { llama_sampler_chain_add(chain, llama_sampler_init_top_p(Float(params.topP), 1)) }
                if params.minP > 0 { llama_sampler_chain_add(chain, llama_sampler_init_min_p(Float(params.minP), 1)) }
                llama_sampler_chain_add(chain, llama_sampler_init_temp(Float(params.temperature)))
                llama_sampler_chain_add(chain, llama_sampler_init_dist(params.seed))
            }
            // Let repetition samplers see recent chat history, so repeated phrases across replies get penalised.
            let historyWindow = max(params.repeatLastN, 512)
            for t in tokens.suffix(historyWindow) { llama_sampler_accept(chain, t) }

            var out: [UInt8] = []
            var pos = tokens.count
            var produced = 0
            var reason: FinishReason = .maxTokens
            var finalText = ""
            let start = Date()

            while produced < params.maxTokens {
                if cancel.isCancelled { reason = cancel.wasInterrupted ? .interrupted : .cancelled; break }
                if pos >= nCtx - 1 { reason = .contextFull; break }
                let tok = llama_sampler_sample(chain, ctx, -1)
                if llama_vocab_is_eog(vocab, tok) { reason = .endOfTurn; break }
                out.append(contentsOf: self.piece(tok))
                produced += 1
                let text = TextUtil.decodeStreaming(out)
                if let cut = TextUtil.firstStop(in: text, stops: params.stopStrings) {
                    finalText = String(text[..<cut])
                    reason = .stopString
                    break
                }
                llama_batch_ext_clear(self.batch)
                self.batchAdd(tok, pos: pos, logits: true)
                let r = llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, self.batch)
                if r != 0 {
                    // Usually iOS refusing GPU work in the background. Start clean next time.
                    llama_memory_clear(mem, true)
                    self.cachedTokens = []
                    reason = r == 1 ? .contextFull : .decodeError
                    break
                }
                self.cachedTokens.append(tok)
                pos += 1
                update(prefill + TextUtil.holdBackPartialStop(text, stops: params.stopStrings))
            }
            if reason != .stopString {
                finalText = String(decoding: out, as: UTF8.self)
                if let cut = TextUtil.firstStop(in: finalText, stops: params.stopStrings) {
                    finalText = String(finalText[..<cut])
                }
            }
            let secs = Date().timeIntervalSince(start)
            return GenResult(text: finalText, reason: reason, tokens: produced,
                             tokensPerSecond: secs > 0 ? Double(produced) / secs : 0)
        }
    }

    // MARK: Queue helper

    private func onQueue<T>(_ work: @escaping () throws -> T) async throws -> T {
        try await withCheckedThrowingContinuation { cont in
            queue.async {
                do { cont.resume(returning: try work()) } catch { cont.resume(throwing: error) }
            }
        }
    }
}
