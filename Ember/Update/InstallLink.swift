import Foundation

/// Builds the iOS install link for an IPA served from this phone.
/// iOS only accepts an HTTPS manifest, so a public service generates one that points back at the local IPA
/// (same approach as Nyxforge).
enum InstallLink {
    private static let safe = CharacterSet(charactersIn: "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789-._~")

    private static func encode(_ s: String) -> String {
        s.addingPercentEncoding(withAllowedCharacters: safe) ?? s
    }

    static func make(bundleID: String, name: String, version: String, fetchURL: String) -> URL? {
        let manifest = "https://api.palera.in/genPlist?bundleid=\(encode(bundleID))&name=\(encode(name))"
            + "&version=\(encode(version))&fetchurl=\(fetchURL)"
        return URL(string: "itms-services://?action=download-manifest&url=" + encode(manifest))
    }
}
