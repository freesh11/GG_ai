import UIKit
@MainActor final class Probe: NSObject {
    static let shared = Probe()
    static var n: [String: Int] = [:]
    private var last = 0.0, link: CADisplayLink?
    static func hit(_ k: String) -> Int { n[k, default: 0] += 1; return 0 }
    static func log(_ s: String) {
        let u = URL(fileURLWithPath: "/tmp/shots/probe.txt")
        let line = Data((String(format: "%.2f ", Date().timeIntervalSince1970) + s + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: u) { h.seekToEndOfFile(); h.write(line); try? h.close() } else { try? line.write(to: u) }
    }
    func start() {
        link = CADisplayLink(target: self, selector: #selector(tick)); link?.add(to: .main, forMode: .common)
        Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { _ in MainActor.assumeIsolated {
            if !Probe.n.isEmpty { Probe.log("redraws \(Probe.n.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }.joined(separator: " "))"); Probe.n = [:] }
        } }
    }
    @objc func tick(_ l: CADisplayLink) {
        if last > 0, l.timestamp - last > 0.045 { Probe.log(String(format: "stall %.0f ms", (l.timestamp - last) * 1000)) }
        last = l.timestamp
    }
}
