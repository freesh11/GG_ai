import Foundation
import llama

/// Text → meaning vectors (bge-small-en-v1.5, 384 numbers, length 1) for chat memory. CPU only, no GPU memory.
/// In Computer mode the PC makes them (nothing AI runs on the phone); otherwise the phone does.
enum Embeddings {
    @MainActor static func embed(_ texts: [String], store: DataStore) async throws -> [[Float]] {
        guard !texts.isEmpty else { return [] }
        let link = store.settings.computer
        if link.enabled { return try await ComputerControl.embed(texts, link: link) }
        return try await LocalEmbedder.shared.embed(texts)
    }
}

/// bge-small-en-v1.5 on the phone's CPU. Its 37 MB file downloads the first time it's needed;
/// until then memory recall just skips (nothing waits for it).
final class LocalEmbedder: @unchecked Sendable {
    static let shared = LocalEmbedder()
    static let remote = URL(string: "https://huggingface.co/CompendiumLabs/bge-small-en-v1.5-gguf/resolve/main/bge-small-en-v1.5-q8_0.gguf")!

    /// Kept out of Documents/Models so it never shows up as a chat model.
    let file: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Memory", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("bge-small-en-v1.5-q8_0.gguf")
    }()

    private let queue = DispatchQueue(label: "embedder", qos: .utility)
    private var model: OpaquePointer?
    private var ctx: OpaquePointer?
    private var batch: OpaquePointer?
    private var vocab: OpaquePointer?
    private var dims = 0
    private var downloading = false

    enum Failure: Error { case notReady, failed }

    func embed(_ texts: [String]) async throws -> [[Float]] {
        guard FileManager.default.fileExists(atPath: file.path) else {
            startDownload()
            throw Failure.notReady
        }
        return try await withCheckedThrowingContinuation { cont in
            queue.async {
                do {
                    try self.loadIfNeeded()
                    cont.resume(returning: try texts.map(self.one))
                } catch { cont.resume(throwing: error) }
            }
        }
    }

    private func startDownload() {
        let start: Bool = queue.sync { if downloading { return false }; downloading = true; return true }
        guard start else { return }
        Task.detached(priority: .utility) {
            defer { self.queue.sync { self.downloading = false } }
            guard let r = try? await URLSession.shared.download(from: LocalEmbedder.remote),
                  (r.1 as? HTTPURLResponse)?.statusCode == 200 else { return }
            try? FileManager.default.removeItem(at: self.file)
            try? FileManager.default.moveItem(at: r.0, to: self.file)
        }
    }

    private func loadIfNeeded() throws {
        if ctx != nil { return }
        llama_backend_init()
        var mp = llama_model_default_params()
        mp.n_gpu_layers = 0
        guard let m = llama_model_load_from_file(file.path, mp) else {
            try? FileManager.default.removeItem(at: file) // damaged download: fetch it again next time
            throw Failure.failed
        }
        var cp = llama_context_default_params()
        cp.embeddings = true
        cp.pooling_type = LLAMA_POOLING_TYPE_CLS // how bge was trained
        cp.n_ctx = 512
        cp.n_batch = 512
        cp.n_ubatch = 512
        cp.n_threads = 2
        cp.n_threads_batch = 2
        cp.offload_kqv = false // CPU only
        cp.op_offload = false
        guard let c = llama_init_from_model(m, cp) else { llama_model_free(m); throw Failure.failed }
        model = m
        ctx = c
        vocab = llama_model_get_vocab(m)
        batch = llama_batch_ext_init(c)
        dims = Int(llama_model_n_embd(m))
    }

    private func one(_ text: String) throws -> [Float] {
        guard let ctx, let batch, let vocab else { throw Failure.failed }
        let cstr = Array(text.utf8CString)
        let len = Int32(cstr.count - 1)
        var toks = [llama_token](repeating: 0, count: Int(len) + 8)
        var n = llama_tokenize(vocab, cstr, len, &toks, Int32(toks.count), true, false)
        if n < 0 {
            toks = [llama_token](repeating: 0, count: Int(-n))
            n = llama_tokenize(vocab, cstr, len, &toks, Int32(toks.count), true, false)
        }
        guard n > 0 else { throw Failure.failed }
        // bge reads at most 512 tokens; keep the start and its closing [SEP].
        var tokens = Array(toks.prefix(Int(n)))
        if tokens.count > 512 { tokens = Array(tokens.prefix(511)) + [tokens[tokens.count - 1]] }

        llama_memory_clear(llama_get_memory(ctx), true)
        llama_batch_ext_clear(batch)
        for (i, t) in tokens.enumerated() {
            let idx = llama_batch_ext_add_token(batch, 0, t)
            guard idx >= 0 else { throw Failure.failed }
            var p = llama_pos(i)
            llama_batch_ext_set_pos(batch, idx, &p)
            llama_batch_ext_set_output_embd(batch, idx, true)
        }
        guard llama_process(ctx, LLAMA_PROCESS_TYPE_DECODE, batch) == 0,
              let e = llama_get_embeddings_seq(ctx, 0) else { throw Failure.failed }
        return Memory.normalized(Array(UnsafeBufferPointer(start: e, count: dims)))
    }
}
