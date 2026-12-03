import Foundation
import Network

/// Finds the System Helper app on this Wi-Fi so the phone connects to the PC without typing anything.
/// System Helper answers on port 8766: /hello says who it is, /pair gives the key while its window is open on the PC.
enum ComputerFinder {
    static let finderPort = 8766

    struct Found { let host: String; let port: Int; let model: String }

    /// Set when iOS refuses local-network access (the Local Network switch for this app is off).
    final class Flag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        var on: Bool { get { lock.lock(); defer { lock.unlock() }; return value } set { lock.lock(); value = newValue; lock.unlock() } }
    }

    private static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 1.5
        c.timeoutIntervalForResource = 3
        return URLSession(configuration: c)
    }()

    /// Runs after unlocking. Leaves things alone if the user turned Computer off on purpose.
    /// Returns a short message for the Computer screen.
    @MainActor @discardableResult
    static func autoConnect(store: DataStore, userAsked: Bool = false) async -> String {
        var link = store.settings.computer
        let neverSetUp = link.key.isEmpty
        guard userAsked || link.enabled || neverSetUp else { return "" }

        // Already working? Nothing to do.
        if link.enabled, link.baseURL != nil, !userAsked,
           (try? await RemoteEngine.shared.connect(link, force: true)) != nil { return "" }

        let lastHost = link.baseURL?.host
        let blocked = Flag()
        let browser = askForLocalNetwork(blocked)
        defer { browser.cancel() }
        guard let hosts = subnetHosts() else {
            return "Your phone isn't on Wi-Fi. Join the same Wi-Fi as your computer, then tap Find my computer."
        }
        var found = await find(preferring: lastHost, blocked: blocked)
        if found == nil {
            // The first search can run while iOS is still asking for local-network permission.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            found = await find(preferring: lastHost, blocked: blocked)
        }
        guard let found else {
            if blocked.on {
                return "Calculator isn't allowed on your local network. Turn it on in iPhone Settings › Privacy & Security › Local Network › Calculator, then tap Find my computer."
            }
            let range = hosts.first.map { $0.split(separator: ".").prefix(3).joined(separator: ".") } ?? "?"
            return "Couldn't find your computer. This phone searched \(hosts.count) addresses starting \(range). — the Address in System Helper on the PC should start the same way; if not, they're on different networks. If it does, press Phone can't connect on the PC and choose Yes."
        }
        link.address = found.port == 8765 ? found.host : "\(found.host):\(found.port)"
        if let key = await pair(host: found.host) { link.key = key }
        guard !link.key.isEmpty else {
            store.settings.computer = link
            return "Found your computer. Open System Helper on the PC (tray icon), then search again to pick up the key."
        }
        link.enabled = true
        store.settings.computer = link
        return found.model.isEmpty ? "Connected to your computer. It's getting the model ready."
                                   : "Connected to your computer (\(found.model))."
    }

    /// iOS doesn't always ask for local-network access for plain web requests, but browsing for a Bonjour
    /// service always does (and lists the app under Settings › Privacy › Local Network). It also reports
    /// for certain when access is off. Keep the returned browser alive for the search, then cancel it.
    static func askForLocalNetwork(_ blocked: Flag) -> NWBrowser {
        let browser = NWBrowser(for: .bonjour(type: "_systemhelper._tcp", domain: nil), using: .tcp)
        browser.stateUpdateHandler = { state in
            if case .waiting(let error) = state, case .dns(let code) = error, code == DNSServiceErrorType(kDNSServiceErr_PolicyDenied) {
                blocked.on = true
            }
        }
        browser.start(queue: .main)
        return browser
    }

    /// Asks every address on this Wi-Fi at once; the last known one is tried first.
    static func find(preferring: String?, blocked: Flag = Flag()) async -> Found? {
        if let preferring, let f = await hello(preferring, blocked) { return f }
        guard let hosts = subnetHosts() else { return nil }
        return await withTaskGroup(of: Found?.self) { group in
            var next = hosts.makeIterator()
            var running = 0
            // A few dozen at a time is fast (about 2 s for a home network) without flooding the Wi-Fi.
            while running < 48, let h = next.next() { group.addTask { await hello(h, blocked) }; running += 1 }
            while let result = await group.next() {
                if let result { group.cancelAll(); return result }
                if let h = next.next() { group.addTask { await hello(h, blocked) } }
            }
            return nil
        }
    }

    private static func hello(_ host: String, _ blocked: Flag) async -> Found? {
        guard let url = URL(string: "http://\(host):\(finderPort)/hello") else { return nil }
        let r: (Data, URLResponse)
        do { r = try await session.data(from: url) } catch {
            if "\((error as NSError).userInfo)".localizedCaseInsensitiveContains("local network prohibited") { blocked.on = true }
            return nil
        }
        guard (r.1 as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: r.0) as? [String: Any],
              obj["app"] as? String == "SystemHelper" else { return nil }
        return Found(host: host, port: obj["port"] as? Int ?? 8765, model: obj["model"] as? String ?? "")
    }

    private static func pair(host: String) async -> String? {
        guard let url = URL(string: "http://\(host):\(finderPort)/pair"),
              let r = try? await session.data(from: url),
              (r.1 as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: r.0) as? [String: Any],
              let key = obj["key"] as? String, !key.isEmpty else { return nil }
        return key
    }

    /// Every address on the Wi-Fi network this phone is on.
    static func subnetHosts() -> [String]? {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0, let first = list else { return nil }
        defer { freeifaddrs(list) }
        for ptr in sequence(first: first, next: { $0.pointee.ifa_next }) {
            let i = ptr.pointee
            guard String(cString: i.ifa_name) == "en0", let addr = i.ifa_addr, let netmask = i.ifa_netmask,
                  addr.pointee.sa_family == UInt8(AF_INET) else { continue }
            let ip = addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            var mask = netmask.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) }
            // shortcut: networks bigger than 256 addresses are searched only around this phone's own /24, enough for home Wi-Fi.
            mask = max(mask, 0xFFFF_FF00)
            let network = ip & mask, broadcast = network | ~mask
            guard broadcast > network + 1 else { return nil }
            return (network + 1 ..< broadcast).filter { $0 != ip }.map {
                "\($0 >> 24 & 255).\($0 >> 16 & 255).\($0 >> 8 & 255).\($0 & 255)"
            }
        }
        return nil
    }
}
