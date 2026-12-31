import Foundation
import Observation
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
    /// Too big for a phone: offered only for the computer (Settings › Computer).
    var pcOnly = false
}

/// Manages GGUF files in Documents/Models (also visible in the Files app under "On My iPhone › Ember").
@MainActor @Observable
final class ModelManager: NSObject {
    var files: [ModelFile] = []
    var downloadProgress: Double? = nil
    var downloadName: String? = nil
    var downloadError: String? = nil
    var importing = false
    /// Set when a download finishes, so the app can switch to the new model.
    /// Saved, because a download can finish while the app is closed.
    var lastInstalled: String? = UserDefaults.standard.string(forKey: "ember.lastInstalled") {
        didSet { UserDefaults.standard.set(lastInstalled, forKey: "ember.lastInstalled") }
    }

    static let shared = ModelManager()
    static let sessionID = "ember.model-downloads"
    /// Given to us by iOS when it wakes the app to finish a background download.
    static var backgroundCompletion: (() -> Void)?

    let dir: URL
    @ObservationIgnored private var session: URLSession!
    @ObservationIgnored private var task: URLSessionDownloadTask?

    static let suggestions: [SuggestedModel] = [
        .init(title: "Lumimaid v0.2 8B", note: "Closest to Chai: casual, affectionate, uncensored. Start here.",
              file: "Lumimaid-v0.2-8B-Q4_K_M-imat.gguf",
              url: "https://huggingface.co/Lewdiculous/Lumimaid-v0.2-8B-GGUF-IQ-Imatrix/resolve/main/Lumimaid-v0.2-8B-Q4_K_M-imat.gguf",
              sizeGB: 4.9, template: "llama3"),
        .init(title: "Mag-Mell 12B Uncensored", note: "Smartest, most natural writing. Slower; may not fit if other apps are open.",
              file: "MN-12B-Mag-Mell-R1-Uncensored.i1-IQ4_XS.gguf",
              url: "https://huggingface.co/mradermacher/MN-12B-Mag-Mell-R1-Uncensored-i1-GGUF/resolve/main/MN-12B-Mag-Mell-R1-Uncensored.i1-IQ4_XS.gguf",
              sizeGB: 6.7, template: "chatml"),
        // Heretic = automatic abliteration (refusals removed); no plain "abliterated" build of these exists.
        .init(title: "Lyra v4 12B Abliterated", note: "Sao10K's Lyra, uncensored. Creative, emotional roleplay. Slower; may not fit if other apps are open.",
              file: "MN-12B-Lyra-v4-Heretic.i1-IQ4_XS.gguf",
              url: "https://huggingface.co/mradermacher/MN-12B-Lyra-v4-Heretic-i1-GGUF/resolve/main/MN-12B-Lyra-v4-Heretic.i1-IQ4_XS.gguf",
              sizeGB: 6.7, template: "chatml"),
        .init(title: "Violet Lotus 12B Abliterated", note: "Uncensored, vivid storytelling merge. Slower; may not fit if other apps are open.",
              file: "MN-Violet-Lotus-12B-Heretic.i1-IQ4_XS.gguf",
              url: "https://huggingface.co/mradermacher/MN-Violet-Lotus-12B-Heretic-i1-GGUF/resolve/main/MN-Violet-Lotus-12B-Heretic.i1-IQ4_XS.gguf",
              sizeGB: 6.7, template: "chatml"),
        .init(title: "Stheno v3.2 8B Abliterated", note: "Uncensored Stheno. Fast and stable.",
              file: "L3-8B-Stheno-v3.2-abliterated.Q4_K_M.gguf",
              url: "https://huggingface.co/mradermacher/L3-8B-Stheno-v3.2-abliterated-GGUF/resolve/main/L3-8B-Stheno-v3.2-abliterated.Q4_K_M.gguf",
              sizeGB: 4.9, template: "llama3"),
        .init(title: "Hermes 3 3B Abliterated", note: "Uncensored and very fast, but forgets sooner.",
              file: "Hermes-3-Llama-3.2-3B-abliterated.Q5_K_M.gguf",
              url: "https://huggingface.co/mradermacher/Hermes-3-Llama-3.2-3B-abliterated-GGUF/resolve/main/Hermes-3-Llama-3.2-3B-abliterated.Q5_K_M.gguf",
              sizeGB: 2.3, template: "chatml"),
        .init(title: "Melody1437 35B-A3B", note: "Computer only. Qwen 3.6 35B retrained for roleplay, including adult roleplay. The most Chai-like.",
              file: "Melody1437-35B-A3B-Q4_K_M.gguf",
              url: "https://huggingface.co/ReadyArt/Melody1437-35B-A3B-GGUF/resolve/main/Melody1437-35B-A3B-Q4_K_M.gguf",
              sizeGB: 21.7, template: "chatml", pcOnly: true),
        // Saved under its own name: the PC and phone treat Q4/Q5 files of one model as the same model otherwise.
        .init(title: "Melody1437 35B-A3B · Q5 (smarter)", note: "Computer only. The same Melody in higher precision: sharper and more consistent, about 15% slower. Needs ~25 GB of RAM.",
              file: "Melody1437-35B-A3B-Q5_K_M-smart.gguf",
              url: "https://huggingface.co/ReadyArt/Melody1437-35B-A3B-GGUF/resolve/main/Melody1437-35B-A3B-Q5_K_M.gguf",
              sizeGB: 25.3, template: "chatml", pcOnly: true),
        .init(title: "Qwen 3.6 35B-A3B StyleTune", note: "Computer only. Qwen 3.6 35B with a fresher, less repetitive roleplay writing style. Just as smart.",
              file: "Qwen3.6-35B-A3B-StyleTune.IQ4_XS.gguf",
              url: "https://huggingface.co/mradermacher/Qwen3.6-35B-A3B-StyleTune-GGUF/resolve/main/Qwen3.6-35B-A3B-StyleTune.IQ4_XS.gguf",
              sizeGB: 18.9, template: "chatml", pcOnly: true),
        // No template: the PC must keep Gemma 4's own (a forced ChatML would break it); the phone formats it itself.
        .init(title: "Gemma 4 26B-A4B StyleTune V2 · uncensored", note: "Computer only. Google's Gemma 4 with refusals removed (heretic) and a fresher, less clichéd roleplay style. Fast: only 4B works at a time.",
              file: "gemma-4-26b-a4b-heretic-styletune-v2-head.i1-Q5_K_M.gguf",
              url: "https://huggingface.co/mradermacher/gemma-4-26b-a4b-heretic-styletune-v2-head-i1-GGUF/resolve/main/gemma-4-26b-a4b-heretic-styletune-v2-head.i1-Q5_K_M.gguf",
              sizeGB: 19.6, template: "", pcOnly: true),
        .init(title: "RPBizkit v2 · Gemma 4 26B-A4B", note: "Computer only. A Gemma 4 roleplay merge to compare with StyleTune. Same speed and prompt.",
              file: "RPBizkit-Gemma4-v2-26B-A4B.i1-Q5_K_M.gguf",
              url: "https://huggingface.co/mradermacher/RPBizkit-Gemma4-v2-26B-A4B-i1-GGUF/resolve/main/RPBizkit-Gemma4-v2-26B-A4B.i1-Q5_K_M.gguf",
              sizeGB: 19.1, template: "", pcOnly: true),
        .init(title: "Irrlicht Untied · Gemma 4 26B-A4B", note: "Computer only. A Gemma 4 roleplay merge praised for emotional nuance.",
              file: "Gemma-4-Irrlicht-Untied-26B-A4B.i1-Q5_K_M.gguf",
              url: "https://huggingface.co/mradermacher/Gemma-4-Irrlicht-Untied-26B-A4B-i1-GGUF/resolve/main/Gemma-4-Irrlicht-Untied-26B-A4B.i1-Q5_K_M.gguf",
              sizeGB: 19.6, template: "", pcOnly: true),
    ]

    /// A model's name to show: its title in the list above, or the file name.
    static func title(for file: String) -> String {
        suggestions.first { ComputerControl.base($0.file) == ComputerControl.base(file) }?.title
            ?? file.replacingOccurrences(of: ".gguf", with: "")
    }

    private override init() {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        dir = docs.appendingPathComponent("Models", isDirectory: true)
        super.init()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        // A background session: iOS keeps downloading even after you leave the app.
        let config = URLSessionConfiguration.background(withIdentifier: ModelManager.sessionID)
        config.isDiscretionary = false
        config.sessionSendsLaunchEvents = true
        config.allowsCellularAccess = true
        config.allowsExpensiveNetworkAccess = true
        config.timeoutIntervalForResource = 60 * 60 * 24
        session = URLSession(configuration: config, delegate: self, delegateQueue: .main)
        refresh()
        restoreDownloadInProgress()
    }

    /// Picks the progress bar back up for a download that kept going while the app was closed.
    private func restoreDownloadInProgress() {
        session.getAllTasks { tasks in
            Task { @MainActor in
                guard self.task == nil,
                      let t = tasks.compactMap({ $0 as? URLSessionDownloadTask }).first(where: { $0.state == .running || $0.state == .suspended })
                else { return }
                self.task = t
                self.downloadName = t.originalRequest?.url?.lastPathComponent
                let expected = t.countOfBytesExpectedToReceive
                self.downloadProgress = expected > 0 ? Double(t.countOfBytesReceived) / Double(expected) : 0
                if t.state == .suspended { t.resume() }
            }
        }
    }

    /// Switches to a model and sets the matching chat template. A fresh install also turns on Chai style.
    func useModel(_ name: String, store: DataStore, freshInstall: Bool) {
        store.settings.selectedModelFile = name
        store.settings.generation.templateOverride =
            ModelManager.suggestions.first(where: { $0.file == name })?.template ?? ""
        if freshInstall { store.settings.defaultPresetID = StylePreset.chaiID }
        ChatController.preload(store: store, models: self)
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

    /// iOS finished delivering background download events; let it know we're done.
    nonisolated func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        Task { @MainActor in
            ModelManager.backgroundCompletion?()
            ModelManager.backgroundCompletion = nil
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
