import Foundation
import UIKit

struct ModelFile: Identifiable, Hashable {
    var id: String { name }
    var name: String
    var size: Int64
    var url: URL
}

struct SuggestedModel: Identifiable {
    var id: String { file }
    var title: String
    var note: String
    var file: String
    var url: String
    var sizeGB: Double
    /// Chat template to use ("llama3" or "chatml"), so nothing leaks into replies.
    var template: String
}

/// Manages GGUF files in Documents/Models (also visible in the Files app under "On My iPhone › Ember").
@MainActor
final class ModelManager: NSObject, ObservableObject {
    @Published var files: [ModelFile] = []
    @Published var downloadProgress: Double? = nil
    @Published var downloadName: String? = nil
    @Published var downloadError: String? = nil
    @Published var importing = false
    /// Set when a download finishes, so the screen can switch to the new model.
    @Published var lastInstalled: String? = nil

    let dir: URL
    private var session: URLSession!
    private var task: URLSessionDownloadTask?

    static let suggestions: [SuggestedModel] = [
        .init(title: "Lumimaid v0.2 8B", note: "Closest to Chai: casual, affectionate, uncensored. Start here.",
              file: "Lumimaid-v0.2-8B-Q4_K_M-imat.gguf",
              url: "https://huggingface.co/Lewdiculous/Lumimaid-v0.2-8B-GGUF-IQ-Imatrix/resolve/main/Lumimaid-v0.2-8B-Q4_K_M-imat.gguf",
              sizeGB: 4.9, template: "llama3"),
        .init(title: "Mag-Mell 12B Uncensored", note: "Smartest, most natural writing. Slower; may not fit if other apps are open.",
              file: "MN-12B-Mag-Mell-R1-Uncensored.i1-IQ4_XS.gguf",
              url: "https://huggingface.co/mradermacher/MN-12B-Mag-Mell-R1-Uncensored-i1-GGUF/resolve/main/MN-12B-Mag-Mell-R1-Uncensored.i1-IQ4_XS.gguf",
              sizeGB: 6.7, template: "chatml"),
        .init(title: "Stheno v3.2 8B Abliterated", note: "Uncensored Stheno. Fast and stable.",
              file: "L3-8B-Stheno-v3.2-abliterated.Q4_K_M.gguf",
              url: "https://huggingface.co/mradermacher/L3-8B-Stheno-v3.2-abliterated-GGUF/resolve/main/L3-8B-Stheno-v3.2-abliterated.Q4_K_M.gguf",
              sizeGB: 4.9, template: "llama3"),
        .init(title: "Hermes 3 3B Abliterated", note: "Uncensored and very fast, but forgets sooner.",
              file: "Hermes-3-Llama-3.2-3B-abliterated.Q5_K_M.gguf",
              url: "https://huggingface.co/mradermacher/Hermes-3-Llama-3.2-3B-abliterated-GGUF/resolve/main/Hermes-3-Llama-3.2-3B-abliterated.Q5_K_M.gguf",
              sizeGB: 2.3, template: "chatml"),
    ]

    override init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dir = docs.appendingPathComponent("Models", isDirectory: true)
        super.init()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        session = URLSession(configuration: .default, delegate: self, delegateQueue: .main)
        refresh()
    }

    func refresh() {
        let keys: [URLResourceKey] = [.fileSizeKey]
        let docs = dir.deletingLastPathComponent()
        // Also pick up GGUFs dropped into the app's top folder via the Files app.
        var found: [ModelFile] = []
        for folder in [dir, docs] {
            let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys)) ?? []
            for u in urls where u.pathExtension.lowercased() == "gguf" {
                let size = (try? u.resourceValues(forKeys: Set(keys)).fileSize).flatMap { $0 } ?? 0
                found.append(ModelFile(name: u.lastPathComponent, size: Int64(size), url: u))
            }
        }
        files = found.sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
    }

    func url(for name: String?) -> URL? {
        guard let name else { return nil }
        return files.first { $0.name == name }?.url
    }

    func delete(_ f: ModelFile) {
        try? FileManager.default.removeItem(at: f.url)
        refresh()
    }

    /// Copies a GGUF picked in the Files app into the app.
    func importFile(_ source: URL) async throws {
        importing = true
        defer { importing = false }
        let dest = dir.appendingPathComponent(source.lastPathComponent)
        try await Task.detached(priority: .userInitiated) {
            let scoped = source.startAccessingSecurityScopedResource()
            defer { if scoped { source.stopAccessingSecurityScopedResource() } }
            if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
            try FileManager.default.copyItem(at: source, to: dest)
        }.value
        refresh()
    }

    // MARK: Downloading

    func download(urlString: String) {
        guard task == nil else { return }
        var s = urlString.trimmingCharacters(in: .whitespacesAndNewlines)
        // Accept Hugging Face "blob" page links too.
        s = s.replacingOccurrences(of: "/blob/", with: "/resolve/")
        guard let url = URL(string: s), url.pathExtension.lowercased() == "gguf" else {
            downloadError = "That link doesn't point to a .gguf file. On Hugging Face, open Files and versions and copy the file's download link."
            return
        }
        downloadError = nil
        downloadName = url.lastPathComponent
        downloadProgress = 0
        UIApplication.shared.isIdleTimerDisabled = true
        task = session.downloadTask(with: url)
        task?.resume()
    }

    func cancelDownload() {
        task?.cancel()
        finishDownload()
    }

    private func finishDownload() {
        task = nil
        downloadProgress = nil
        downloadName = nil
        UIApplication.shared.isIdleTimerDisabled = false
    }
}

extension ModelManager: URLSessionDownloadDelegate {
    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData bytesWritten: Int64, totalBytesWritten: Int64,
                                totalBytesExpectedToWrite: Int64) {
        guard totalBytesExpectedToWrite > 0 else { return }
        let p = Double(totalBytesWritten) / Double(totalBytesExpectedToWrite)
        MainActor.assumeIsolated { self.downloadProgress = p }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        // The temp file is deleted when this returns, so move it now.
        let name = downloadTask.originalRequest?.url?.lastPathComponent ?? "model.gguf"
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dest = docs.appendingPathComponent("Models", isDirectory: true).appendingPathComponent(name)
        let status = (downloadTask.response as? HTTPURLResponse)?.statusCode ?? 200
        var errorText: String? = nil
        if status >= 400 {
            errorText = "Download failed (HTTP \(status)). Check the link."
        } else {
            do {
                if FileManager.default.fileExists(atPath: dest.path) { try FileManager.default.removeItem(at: dest) }
                try FileManager.default.moveItem(at: location, to: dest)
            } catch {
                errorText = "Couldn't save the file: \(error.localizedDescription)"
            }
        }
        MainActor.assumeIsolated {
            self.downloadError = errorText
            self.finishDownload()
            self.refresh()
            if errorText == nil { self.lastInstalled = name }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let error else { return }
        let cancelled = (error as NSError).code == NSURLErrorCancelled
        MainActor.assumeIsolated {
            if !cancelled { self.downloadError = "Download stopped: \(error.localizedDescription). Keep the app open while downloading." }
            self.finishDownload()
        }
    }
}
