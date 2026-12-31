import Foundation

/// What ChatController needs from a model: the phone's own (LlamaEngine) or the computer's (RemoteEngine).
protocol ChatEngine: AnyObject {
    func templateKind(override: String?) -> TemplateKind
    func countTokens(messages: [PromptMessage], addAssistant: Bool, templateOverride: String?, suffix: String) async -> Int?
    func prefill(messages: [PromptMessage], templateOverride: String?) async throws
    func generate(messages: [PromptMessage], templateOverride: String?, prefill: String, params: GenParams,
                  cancel: CancelToken, update: @escaping (String) -> Void) async throws -> GenResult
}

extension LlamaEngine: ChatEngine {}

enum RemoteError: LocalizedError, Equatable {
    case unreachable, badKey, server(Int, String)
    var errorDescription: String? {
        switch self {
        case .unreachable: return "Can't reach your computer. Check it's on, on the same Wi-Fi, and System Helper is running."
        case .badKey: return "Your computer turned down the key. Check the key in Settings › Computer."
        case .server(let code, let msg): return "Your computer said: \(msg.isEmpty ? "error \(code)" : msg)"
        }
    }
}

/// Chats with llama-server on the user's PC (started by the System Helper tray app) over Wi-Fi.
/// The prompt is built and formatted here exactly as for the phone's model; the PC only reads it and writes the reply.
/// The phone's chat-template setting is for its own model, so this always uses the PC model's template.
final class RemoteEngine: ChatEngine, @unchecked Sendable {
    static let shared = RemoteEngine()

    private let lock = NSLock()
    private var link = ComputerLink()
    private var template: String?
    private var modelName = ""
    private var checkedAt: Date?
    private var speed = 0.0
    private var timing = ""

    /// The computer's model, e.g. "Qwen3.6-35B-A3B-Q4_K_M".
    var currentModel: String { locked { modelName } }

    /// The last check or reply reached the computer.
    var reachable: Bool { locked { checkedAt != nil } }

    /// Tokens a second of the last reply written on the computer.
    var lastSpeed: Double { locked { speed } }
    /// How the last reply went on the PC: what it had to re-read, how long that took, how fast it wrote.
    var lastTiming: String { locked { timing } }

    private func locked<T>(_ body: () -> T) -> T { lock.lock(); defer { lock.unlock() }; return body() }

    /// Checks the computer answers with this key and reads its model's chat template. Returns the model name.
    @discardableResult
    func connect(_ newLink: ComputerLink, force: Bool = false) async throws -> String {
        let fresh = locked { link == newLink && template != nil && (checkedAt.map { Date().timeIntervalSince($0) < 60 } ?? false) }
        if fresh && !force { return locked { modelName } }
        locked { if link != newLink { checkedAt = nil }; link = newLink }
        let props: [String: Any]
        do { props = try await json("props", timeout: 4) } catch { locked { checkedAt = nil }; throw error }
        let path = props["model_path"] as? String ?? ""
        let name = path.split(whereSeparator: { $0 == "/" || $0 == "\\" }).last.map { String($0) } ?? path
        let model = name.hasSuffix(".gguf") ? String(name.dropLast(5)) : name
        locked {
            template = props["chat_template"] as? String ?? "chatml"
            modelName = model
            checkedAt = Date()
        }
        return model
    }

    func templateKind(override: String?) -> TemplateKind {
        LlamaEngine.kind(of: locked { template } ?? "chatml")
    }

    private func format(_ messages: [PromptMessage], addAssistant: Bool) -> String? {
        LlamaEngine.format(messages, addAssistant: addAssistant, templates: [locked { template }].compactMap { $0 })
    }

    func countTokens(messages: [PromptMessage], addAssistant: Bool, templateOverride: String?, suffix: String) async -> Int? {
        guard let text = format(messages, addAssistant: addAssistant),
              let r = try? await json("tokenize", body: ["content": text + suffix, "add_special": true]),
              let tokens = r["tokens"] as? [Any] else { return nil }
        return tokens.count
    }

    func prefill(messages: [PromptMessage], templateOverride: String?) async throws {
        guard let text = format(messages, addAssistant: false) else { return }
        _ = try await json("completion", body: ["prompt": text, "n_predict": 0, "cache_prompt": true], timeout: 300)
    }

    func generate(messages: [PromptMessage], templateOverride: String?, prefill: String, params: GenParams,
                  cancel: CancelToken, update: @escaping (String) -> Void) async throws -> GenResult {
        guard let formatted = format(messages, addAssistant: true) else { throw EngineError.templateFailed }
        // Qwen 3 models write a long <think> section first; this empty one is their official "answer directly" switch.
        // Qwen-based tunes (Melody1437...) don't say "qwen3" in their name, so their chat template decides too.
        // Every Qwen 3.x-based model thinks by default, including tunes whose names don't say "qwen" (Melody1437).
        let thinks = locked {
            let n = modelName.lowercased(), t = template ?? ""
            if t.contains("<|turn>") { return false } // Gemma 4: its format already switches thinking off
            return n.contains("qwen3") || n.contains("-a3b") || t.contains("think")
        }
        let skipThinking = thinks ? "<think>\n\n</think>\n\n" : ""
        var prompt = formatted + skipThinking
        var thought = ""
        if prompt.hasSuffix(LlamaEngine.thoughtOpen) {
            if prefill.isEmpty { thought = LlamaEngine.thoughtOpen } // the server only sends what follows it
            else { prompt = String(prompt.dropLast("\nWhere:".count)) + "\n<channel|>" } // continuing a reply: no new thought
        }
        var body: [String: Any] = [
            "prompt": prompt + prefill, "stream": true, "cache_prompt": true,
            "n_predict": params.maxTokens, "temperature": params.temperature,
            "top_k": params.topK, "top_p": params.topP, "min_p": params.minP,
            "repeat_penalty": params.repeatPenalty, "repeat_last_n": params.repeatLastN,
            "dry_multiplier": params.dryMultiplier, "dry_base": params.dryBase,
            "dry_allowed_length": params.dryAllowedLength, "dry_penalty_last_n": max(params.repeatLastN, 2048), // the last several replies, not just one or two
            "dry_sequence_breakers": ["\n", ":", "\"", "*"],
            "stop": params.stopStrings, "seed": Int(params.seed),
            "xtc_probability": params.xtcProbability, "xtc_threshold": 0.1,
        ]
        // Min-P keeps a few dozen words at most, so check only the 1000 likeliest for repeats instead of all 262,000.
        // Same odds, about 1 to 2 ms less for every token.
        if params.topK == 0 && params.minP > 0 {
            body["top_k"] = 1000
            body["samplers"] = ["top_k", "penalties", "dry", "top_n_sigma", "typ_p", "top_p", "min_p", "xtc", "temperature"]
        }
        let req = try request("completion", body: body, timeout: 300)

        final class Box: @unchecked Sendable { var text = ""; var reason = FinishReason.endOfTurn; var tokens = 0; var speed = 0.0; var timing = "" }
        let box = Box()
        box.text = thought // stripThink hides it, live and in the finished reply
        let stream = Task {
            let (bytes, response) = try await URLSession.shared.bytes(for: req)
            try await self.check(response) { try await bytes.reduce(into: Data()) { $0.append($1) } }
            for try await line in bytes.lines {
                guard line.hasPrefix("data: "),
                      let obj = try? JSONSerialization.jsonObject(with: Data(line.dropFirst(6).utf8)) as? [String: Any]
                else { continue }
                if let err = obj["error"] as? [String: Any] {
                    throw RemoteError.server(err["code"] as? Int ?? 500, err["message"] as? String ?? "")
                }
                if let piece = obj["content"] as? String, !piece.isEmpty {
                    box.text += piece
                    update(box.text)
                }
                if obj["stop"] as? Bool == true {
                    switch obj["stop_type"] as? String {
                    case "limit": box.reason = .maxTokens
                    case "word": box.reason = .stopString
                    default: box.reason = (obj["truncated"] as? Bool == true) ? .contextFull : .endOfTurn
                    }
                    box.tokens = obj["tokens_predicted"] as? Int ?? 0
                    let t = obj["timings"] as? [String: Any]
                    box.speed = t?["predicted_per_second"] as? Double ?? 0
                    let read = t?["prompt_n"] as? Int ?? 0, readMs = t?["prompt_ms"] as? Double ?? 0
                    let total = read + (obj["tokens_cached"] as? Int ?? 0)
                    box.timing = String(format: "re-read %d of %d prompt tokens in %.1f s, then wrote %d tokens at %.1f tok/s",
                                        read, total, readMs / 1000, box.tokens, box.speed)
                    break
                }
            }
        }
        // The token is polled, so watch it and drop the connection (which stops the PC) when it's set.
        let watcher = Task {
            while !Task.isCancelled {
                if cancel.isCancelled { stream.cancel(); return }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
        }
        defer { watcher.cancel() }
        do {
            try await stream.value
        } catch {
            if cancel.isCancelled {
                return GenResult(text: box.text, reason: cancel.wasInterrupted ? .interrupted : .cancelled,
                                 tokens: 0, tokensPerSecond: 0)
            }
            throw mapped(error)
        }
        if box.speed > 0 { locked { speed = box.speed; timing = box.timing } }
        return GenResult(text: box.text, reason: box.reason, tokens: box.tokens, tokensPerSecond: box.speed)
    }

    // MARK: HTTP

    private func request(_ path: String, body: [String: Any]?, timeout: TimeInterval) throws -> URLRequest {
        let l = locked { link }
        guard let base = l.baseURL, let url = URL(string: path, relativeTo: base) else { throw RemoteError.unreachable }
        var r = URLRequest(url: url, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: timeout)
        if let body {
            r.httpMethod = "POST"
            r.httpBody = try JSONSerialization.data(withJSONObject: body)
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        if !l.key.isEmpty { r.setValue("Bearer \(l.key)", forHTTPHeaderField: "Authorization") }
        return r
    }

    private func json(_ path: String, body: [String: Any]? = nil, timeout: TimeInterval = 20) async throws -> [String: Any] {
        do {
            let (data, response) = try await URLSession.shared.data(for: request(path, body: body, timeout: timeout))
            try await check(response) { data }
            return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
        } catch {
            throw mapped(error)
        }
    }

    private func check(_ response: URLResponse, body: () async throws -> Data) async throws {
        guard let http = response as? HTTPURLResponse else { throw RemoteError.unreachable }
        if http.statusCode == 401 { throw RemoteError.badKey }
        guard http.statusCode == 200 else {
            let data = (try? await body()) ?? Data()
            let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
            let msg = (obj?["error"] as? [String: Any])?["message"] as? String ?? String(decoding: data.prefix(300), as: UTF8.self)
            throw RemoteError.server(http.statusCode, msg)
        }
    }

    /// Network failures mean "check again next time" instead of trusting the last successful check.
    private func mapped(_ error: Error) -> Error {
        if case RemoteError.badKey = error { locked { checkedAt = nil } }
        if error is URLError {
            locked { checkedAt = nil }
            return RemoteError.unreachable
        }
        return error
    }
}
