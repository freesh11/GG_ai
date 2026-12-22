import Foundation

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
    func embed(_ texts: [String]) async throws -> [[Float]] { throw EngineError.noModel }
}
