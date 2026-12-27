import Foundation

/// What System Helper on the PC reports: the running model, download progress, files it has, engine settings.
struct PCState: Decodable, Equatable {
    struct Download: Decodable, Equatable { let file: String; let done: Int64; let total: Int64 }
    let current: String
    let title: String
    let ready: Bool
    let status: String
    let error: String
    let downloading: Download?
    let downloaded: [String]
    let context: Int
    let compact: Bool
    let gpu: Bool
    /// System Helper's build, the newest one on GitHub, and whether it's updating itself (nil on older versions).
    let version: Int?
    let latest: Int?
    let updating: Bool?
    var updateAvailable: Bool { (version ?? 0) > 0 && (latest ?? 0) > (version ?? 0) }
}

/// Remote control for System Helper (its port 8766, with the same key as the engine).
enum ComputerControl {
    /// The model's name without its size tag, so Q4_K_M and IQ4_XS files of one model count as the same model.
    /// Same rule as Helper.Base on the PC.
    static func base(_ file: String) -> String {
        let name = file.hasSuffix(".gguf") ? String(file.dropLast(5)) : file
        guard let r = name.range(of: #"[.-](?:i1-)?I?Q\d\w*(?:-imat)?$"#, options: [.regularExpression, .caseInsensitive]) else {
            return name.lowercased()
        }
        return String(name[..<r.lowerBound]).lowercased()
    }

    static func state(_ link: ComputerLink) async throws -> PCState {
        try JSONDecoder().decode(PCState.self, from: try await call("state", link: link))
    }

    /// Runs one of the phone's models on the PC; the PC downloads it first if it doesn't have it.
    static func use(_ m: SuggestedModel, link: ComputerLink) async throws {
        _ = try await call("use", link: link, body: ["title": m.title, "file": m.file, "url": m.url, "template": m.template])
    }

    /// System Helper downloads its newest build from GitHub and restarts itself.
    static func updateHelper(_ link: ComputerLink) async throws {
        _ = try await call("update", link: link, body: [:])
    }

    static func cancelDownload(_ link: ComputerLink) async throws {
        _ = try await call("cancel", link: link, body: [:])
    }

    /// Memory vectors from the PC's bge-small (CPU only there too). Needs a System Helper that has /embed.
    static func embed(_ texts: [String], link: ComputerLink) async throws -> [[Float]] {
        let data = try await call("embed", link: link, body: ["input": texts])
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let items = obj["data"] as? [[String: Any]], items.count == texts.count else {
            throw RemoteError.server(500, "Couldn't read memory vectors from your computer.")
        }
        return items.sorted { ($0["index"] as? Int ?? 0) < ($1["index"] as? Int ?? 0) }
            .map { ($0["embedding"] as? [NSNumber] ?? []).map(\.floatValue) }
    }

    /// A memory summary/facts pass on the PC's small notes model (Qwen 3.5 4B), which falls back to the chat model
    /// there. Answers the model's JSON text.
    /// `light`: a small per-reply job (the scene tracker) that must never borrow the chat model.
    static func memoryChat(_ messages: [PromptMessage], link: ComputerLink, light: Bool = false) async throws -> String {
        let data = try await call(light ? "memory-chat?light=1" : "memory-chat", link: link, body: [
            "messages": messages.map { ["role": $0.role, "content": $0.content] },
            "temperature": 0.1, "max_tokens": light ? 450 : 1000,
            "response_format": ["type": "json_object"],
            "chat_template_kwargs": ["enable_thinking": false],
        ], slow: true)
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let choice = (obj["choices"] as? [[String: Any]])?.first,
              let text = (choice["message"] as? [String: Any])?["content"] as? String else {
            throw RemoteError.server(500, "Couldn't read the memory notes from your computer.")
        }
        return text
    }

    /// Settings › Model (context, 8-bit cache, GPU) runs the PC's engine while Computer is on.
    /// Sends them when they differ from what the PC has; the PC restarts its engine to apply them.
    @MainActor static func syncSettings(store: DataStore) async {
        let link = store.settings.computer, g = store.settings.generation
        guard link.enabled, link.baseURL != nil, let pc = try? await state(link) else { return }
        guard pc.context != g.contextSize || pc.compact != g.compactCache || pc.gpu != g.useGPU else { return }
        _ = try? await call("settings", link: link, body: ["context": g.contextSize, "compact": g.compactCache, "gpu": g.useGPU])
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 30 // the PC may be starting its memory model
        return URLSession(configuration: c)
    }()
    private static let slowSession: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 180 // a memory pass can run on the PC's CPU
        return URLSession(configuration: c)
    }()

    private static func call(_ path: String, link: ComputerLink, body: [String: Any]? = nil,
                             slow: Bool = false) async throws -> Data {
        guard let host = link.baseURL?.host, let url = URL(string: "http://\(host):\(ComputerFinder.finderPort)/\(path)") else {
            throw RemoteError.unreachable
        }
        var req = URLRequest(url: url)
        req.setValue("Bearer \(link.key)", forHTTPHeaderField: "Authorization")
        if let body {
            req.httpMethod = "POST"
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        }
        let result: (Data, URLResponse)
        do { result = try await (slow ? slowSession : session).data(for: req) } catch { throw RemoteError.unreachable }
        let code = (result.1 as? HTTPURLResponse)?.statusCode ?? 0
        if code == 401 { throw RemoteError.badKey }
        guard code == 200 else {
            let msg = (try? JSONSerialization.jsonObject(with: result.0) as? [String: Any])?["error"] as? String ?? ""
            throw RemoteError.server(code, msg)
        }
        return result.0
    }
}
