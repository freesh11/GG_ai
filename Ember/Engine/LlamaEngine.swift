import Foundation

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

// SIMULATOR STAND-IN (test branch only)
final class LlamaEngine: @unchecked Sendable {
    static let shared = LlamaEngine()
    var loadedPath: String? { nil }
    func load(path: String, contextSize: Int, useGPU: Bool, threads: Int, compactCache: Bool = true) async throws { throw EngineError.noModel }
    func unload() async {}
    static func format(_ messages: [PromptMessage], addAssistant: Bool, templates: [String]) -> String? { gemma4(messages, addAssistant: addAssistant) }
    func templateKind(override: String?) -> TemplateKind { .chatml }
    func countTokens(messages: [PromptMessage], addAssistant: Bool, templateOverride: String?, suffix: String) async -> Int? { 0 }
    func prefill(messages: [PromptMessage], templateOverride: String?) async throws {}
    func generate(messages: [PromptMessage], templateOverride: String?, prefill: String, params: GenParams,
                  cancel: CancelToken, update: @escaping (String) -> Void) async throws -> GenResult { throw EngineError.noModel }
    static func gemma4(_ messages: [PromptMessage], addAssistant: Bool) -> String {
        var out = ""
        for m in messages {
            let role = m.role == "assistant" ? "model" : m.role
            out += "<|turn>\(role)\n" + m.content.trimmingCharacters(in: .whitespacesAndNewlines) + "<turn|>\n"
        }
        if addAssistant { out += "<|turn>model\n<|channel>thought\n<channel|>" }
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

}
