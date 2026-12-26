import Foundation
import Observation
import UIKit
import Network
import Security
import Zip
import Zsign

/// Updates the app from a new Calculator.ipa: signs it on the phone with your certificate,
/// serves it locally and asks iOS to install it over this app (chats and models are kept).
@MainActor @Observable
final class AppUpdater {
    static let shared = AppUpdater()
    static let latestIPA = URL(string: "https://github.com/freesh11/GG_ai/releases/download/latest/Calculator.ipa")!

    var status: String? = nil
    var error: String? = nil
    var busy = false
    private(set) var hasP12 = false
    private(set) var hasProfile = false

    private let dir: URL
    var p12URL: URL { dir.appendingPathComponent("certificate.p12") }
    var profileURL: URL { dir.appendingPathComponent("profile.mobileprovision") }
    @ObservationIgnored private var server: LocalFileServer?
    @ObservationIgnored private var backgroundTask: UIBackgroundTaskIdentifier = .invalid

    enum UpdateError: LocalizedError {
        case noCertificate, notAnApp, wrongApp, signFailed, download(Int)
        var errorDescription: String? {
            switch self {
            case .noCertificate: return "Add your .p12, its password and your .mobileprovision first."
            case .notAnApp: return "That file isn't an app IPA."
            case .wrongApp: return "That IPA isn't Calculator. Only Calculator updates can be installed here."
            case .signFailed: return "Signing failed. Check the certificate password and that the .p12 and .mobileprovision belong together."
            case .download(let code): return "Couldn't download the latest build (HTTP \(code))."
            }
        }
    }

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        dir = base.appendingPathComponent("Signing", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        refreshCertificateState()
    }

    /// Newest build published on GitHub, once checked.
    private(set) var latestBuild: Int? = nil
    @ObservationIgnored private var lastCheck: Date?

    var installedBuild: Int { Int(Bundle.main.infoDictionary?["CFBundleVersion"] as? String ?? "") ?? 0 }
    var updateAvailable: Bool { (latestBuild ?? 0) > installedBuild }

    /// Reads the build number from the "latest" release notes ("Build 25, from …"). Quiet on failure.
    /// At most every 15 minutes, well inside GitHub's 60 requests an hour without sign-in.
    func checkForUpdate() async {
        // The Keychain can't be read while the phone is locked, so an app woken in the background starts without it.
        if password.isEmpty, let p = Keychain.read() { password = p }
        if let lastCheck, Date().timeIntervalSince(lastCheck) < 15 * 60 { return }
        lastCheck = Date()
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/freesh11/GG_ai/releases/tags/latest")!,
                             cachePolicy: .reloadIgnoringLocalCacheData)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        guard let result = try? await URLSession.shared.data(for: req),
              (result.1 as? HTTPURLResponse)?.statusCode == 200,
              let json = try? JSONSerialization.jsonObject(with: result.0) as? [String: Any],
              let notes = json["body"] as? String,
              let build = AppUpdater.buildNumber(in: notes) else { return }
        latestBuild = build
    }

    nonisolated static func buildNumber(in notes: String) -> Int? {
        guard let r = notes.range(of: #"Build \d+"#, options: .regularExpression) else { return nil }
        return Int(notes[r].dropFirst("Build ".count))
    }

    var currentBuild: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "?") (build \(info?["CFBundleVersion"] as? String ?? "?"))"
    }

    // MARK: Certificate

    var password = Keychain.read() ?? "" { didSet { Keychain.save(password) } }

    var ready: Bool { hasP12 && hasProfile && !password.isEmpty }

    func importP12(_ url: URL) { copy(url, to: p12URL) }
    func importProfile(_ url: URL) { copy(url, to: profileURL) }

    func removeCertificate() {
        try? FileManager.default.removeItem(at: p12URL)
        try? FileManager.default.removeItem(at: profileURL)
        password = ""
        refreshCertificateState()
    }

    private func copy(_ src: URL, to dest: URL) {
        let scoped = src.startAccessingSecurityScopedResource()
        defer { if scoped { src.stopAccessingSecurityScopedResource() } }
        try? FileManager.default.removeItem(at: dest)
        do { try FileManager.default.copyItem(at: src, to: dest) } catch { self.error = error.localizedDescription }
        refreshCertificateState()
    }

    private func refreshCertificateState() {
        hasP12 = FileManager.default.fileExists(atPath: p12URL.path)
        hasProfile = FileManager.default.fileExists(atPath: profileURL.path)
    }

    // MARK: Updating

    /// Downloads the newest build from your GitHub releases, then installs it.
    func updateFromGitHub() {
        start {
            self.status = "Downloading the latest build…"
            let request = URLRequest(url: AppUpdater.latestIPA, cachePolicy: .reloadIgnoringLocalCacheData)
            let (tmp, response) = try await URLSession.shared.download(for: request)
            let code = (response as? HTTPURLResponse)?.statusCode ?? 200
            guard code < 400 else { throw UpdateError.download(code) }
            return tmp
        }
    }

    /// Installs a Calculator.ipa picked in Files.
    func updateFromIPA(_ url: URL) {
        start { url }
    }

    private func start(_ getIPA: @escaping @MainActor () async throws -> URL) {
        guard !busy else { return }
        error = nil
        guard ready else { error = UpdateError.noCertificate.localizedDescription; return }
        busy = true
        Task {
            defer { busy = false }
            do {
                let ipa = try await getIPA()
                status = "Signing with your certificate…"
                let bundleID = Bundle.main.bundleIdentifier ?? "com.ember.app"
                let (p12, profile, pass) = (p12URL, profileURL, password)
                let signed = try await Task.detached(priority: .userInitiated) {
                    try AppUpdater.sign(ipa: ipa, p12: p12, profile: profile, password: pass, bundleID: bundleID)
                }.value
                status = "Starting install…"
                try await install(signed.ipa, bundleID: bundleID, version: signed.version)
                status = "Tap Install on the iOS prompt. The app will close and reopen updated."
            } catch {
                status = nil
                self.error = error.localizedDescription
            }
        }
    }

    /// Unzips, checks it's this app, signs it with the user's certificate and re-zips. Runs off the main thread.
    nonisolated static func sign(ipa: URL, p12: URL, profile: URL, password: String, bundleID: String) throws -> (ipa: URL, version: String) {
        let fm = FileManager.default
        let work = fm.temporaryDirectory.appendingPathComponent("update-\(UUID().uuidString)", isDirectory: true)
        try fm.createDirectory(at: work, withIntermediateDirectories: true)
        let zipCopy = work.appendingPathComponent("in.zip")
        let scoped = ipa.startAccessingSecurityScopedResource()
        defer { if scoped { ipa.stopAccessingSecurityScopedResource() } }
        try fm.copyItem(at: ipa, to: zipCopy)

        let unpacked = work.appendingPathComponent("unpacked", isDirectory: true)
        do { try Zip.unzipFile(zipCopy, destination: unpacked, overwrite: true, password: nil) } catch { throw UpdateError.notAnApp }
        let payload = unpacked.appendingPathComponent("Payload", isDirectory: true)
        guard let app = (try? fm.contentsOfDirectory(at: payload, includingPropertiesForKeys: nil))?
            .first(where: { $0.pathExtension == "app" }) else { throw UpdateError.notAnApp }

        // Only ever install this app over itself.
        let info = NSDictionary(contentsOf: app.appendingPathComponent("Info.plist"))
        let myExecutable = Bundle.main.infoDictionary?["CFBundleExecutable"] as? String
        guard let info, let exe = info["CFBundleExecutable"] as? String, exe == myExecutable else { throw UpdateError.wrongApp }

        // zsign always calls the completion block, so it must not be nil (a nil block crashes the app).
        guard Zsign.sign(appPath: app.path, provisionPath: profile.path, p12Path: p12.path,
                         p12Password: password, customIdentifier: bundleID, completion: { _ in })
        else { throw UpdateError.signFailed }

        let out = work.appendingPathComponent("signed.zip")
        try Zip.zipFiles(paths: [payload], zipFilePath: out, password: nil, progress: nil)
        try? fm.removeItem(at: unpacked)
        try? fm.removeItem(at: zipCopy)
        return (out, info["CFBundleShortVersionString"] as? String ?? "1.0")
    }

    private func install(_ ipa: URL, bundleID: String, version: String) async throws {
        server?.stop()
        let server = try LocalFileServer(file: ipa)
        self.server = server
        let port = try await server.start()
        // Keep the server alive while iOS downloads the IPA from it.
        backgroundTask = UIApplication.shared.beginBackgroundTask { [weak self] in
            MainActor.assumeIsolated { self?.finishServing() }
        }
        guard let link = InstallLink.make(bundleID: bundleID, name: "Calculator", version: version,
                                          fetchURL: "http://127.0.0.1:\(port)/Calculator.ipa") else { return }
        _ = await UIApplication.shared.open(link)
        // Stop serving after a few minutes either way.
        Task { [weak self] in
            try? await Task.sleep(nanoseconds: 300 * 1_000_000_000)
            self?.finishServing()
        }
    }

    private func finishServing() {
        server?.stop()
        server = nil
        if backgroundTask != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundTask)
            backgroundTask = .invalid
        }
    }
}

/// Serves one file over plain HTTP on 127.0.0.1 so iOS can install it.
final class LocalFileServer: @unchecked Sendable {
    private let listener: NWListener
    private let data: Data
    private let queue = DispatchQueue(label: "ember.update-server")

    private final class Once: @unchecked Sendable { var done = false }

    init(file: URL) throws {
        data = try Data(contentsOf: file, options: .mappedIfSafe)
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        listener = try NWListener(using: params)
    }

    func start() async throws -> UInt16 {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<UInt16, Error>) in
            let once = Once()
            listener.stateUpdateHandler = { [listener] state in
                guard !once.done else { return }
                switch state {
                case .ready:
                    once.done = true
                    cont.resume(returning: listener.port?.rawValue ?? 0)
                case .failed(let e):
                    once.done = true
                    cont.resume(throwing: e)
                default: break
                }
            }
            listener.newConnectionHandler = { [weak self] c in self?.serve(c) }
            listener.start(queue: queue)
        }
    }

    private func serve(_ c: NWConnection) {
        c.start(queue: queue)
        let body = data
        c.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) { request, _, _, _ in
            let head = String(decoding: request ?? Data(), as: UTF8.self)
            let (status, range) = LocalFileServer.byteRange(header: head, size: body.count)
            var response = "HTTP/1.1 \(status)\r\nContent-Type: application/octet-stream\r\nAccept-Ranges: bytes\r\n"
                + "Content-Length: \(range.count)\r\nConnection: close\r\n"
            if status.hasPrefix("206") {
                response += "Content-Range: bytes \(range.lowerBound)-\(range.upperBound - 1)/\(body.count)\r\n"
            }
            var out = Data((response + "\r\n").utf8)
            if !head.hasPrefix("HEAD") { out.append(body.subdata(in: range)) }
            c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
        }
    }

    func stop() { listener.cancel() }

    /// iOS's installer downloads in pieces ("Range: bytes=a-b"), so answer with just that piece.
    static func byteRange(header: String, size: Int) -> (status: String, range: Range<Int>) {
        let full = (status: "200 OK", range: 0..<size)
        guard let line = header.components(separatedBy: "\r\n").first(where: { $0.lowercased().hasPrefix("range: bytes=") })
        else { return full }
        guard let spec = line.dropFirst("range: bytes=".count).split(separator: ",").first else { return full }
        let parts = spec.split(separator: "-", omittingEmptySubsequences: false).map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard parts.count == 2 else { return full }
        var start: Int, end: Int
        switch (parts[0], parts[1]) {
        case let (a?, b?): (start, end) = (a, min(b, size - 1))
        case let (a?, nil): (start, end) = (a, size - 1)
        case let (nil, n?): (start, end) = (max(0, size - n), size - 1)
        default: return full
        }
        guard start <= end, start < size else { return (status: "416 Range Not Satisfiable", range: 0..<0) }
        return (status: "206 Partial Content", range: start..<(end + 1))
    }
}

/// Stores the certificate password in the iOS Keychain (this device only).
enum Keychain {
    private static let base: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "ember.signing",
        kSecAttrAccount as String: "p12-password",
    ]

    static func save(_ value: String) {
        SecItemDelete(base as CFDictionary)
        guard !value.isEmpty else { return }
        var item = base
        item[kSecValueData as String] = Data(value.utf8)
        item[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        SecItemAdd(item as CFDictionary, nil)
    }

    static func read() -> String? {
        var query = base
        query[kSecReturnData as String] = true
        query[kSecMatchLimit as String] = kSecMatchLimitOne
        var out: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &out) == errSecSuccess, let data = out as? Data else { return nil }
        return String(data: data, encoding: .utf8)
    }
}
