import Foundation
import SwiftUI
import UIKit
import Security

/// X's weighted length: most Latin text counts 1 per character, CJK and emoji 2, any URL 23.
enum XText {
    static let limit = 280

    static func weightedLength(_ text: String) -> Int {
        var count = 0
        var rest = text
        if let re = try? NSRegularExpression(pattern: "https?://\\S+") {
            let ns = text as NSString
            let matches = re.matches(in: text, range: NSRange(location: 0, length: ns.length))
            count += matches.count * 23
            rest = re.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: ns.length), withTemplate: "")
        }
        for scalar in rest.unicodeScalars {
            let c = scalar.value
            let light = c <= 4351 || (8192...8205).contains(c) || (8208...8223).contains(c) || (8242...8247).contains(c)
            count += light ? 1 : 2
        }
        return count
    }

    static func isValid(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return !t.isEmpty && weightedLength(t) <= limit
    }

    /// Accepts an x.com / twitter.com post link or a bare post ID.
    static func normalizedQuoteURL(_ raw: String) -> String? {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.isEmpty { return nil }
        if s.allSatisfy(\.isNumber) { return "https://x.com/i/status/\(s)" }
        guard let url = URL(string: s), let host = url.host?.lowercased(),
              ["x.com", "www.x.com", "twitter.com", "www.twitter.com", "mobile.twitter.com", "mobile.x.com"].contains(host) else { return nil }
        let parts = url.path.split(separator: "/")
        guard parts.count >= 3, parts[1] == "status", parts[2].allSatisfy(\.isNumber) else { return nil }
        return "https://x.com/\(parts[0])/status/\(parts[2])"
    }
}

enum Fmt {
    /// 950 -> "950", 1_234 -> "1.2K", 3_400_000 -> "3.4M"
    static func compact(_ n: Int) -> String {
        let a = abs(n)
        func f(_ v: Double, _ s: String) -> String {
            // Three digits or more need no decimal: 145.9K reads as 146K.
            if abs(v) >= 100 { return String(Int(v.rounded())) + s }
            let r = (v * 10).rounded() / 10
            return (r == r.rounded() ? String(Int(r)) : String(format: "%.1f", r)) + s
        }
        if a >= 1_000_000_000 { return f(Double(n) / 1e9, "B") }
        if a >= 1_000_000 { return f(Double(n) / 1e6, "M") }
        if a >= 10_000 || a >= 1_000 { return f(Double(n) / 1e3, "K") }
        return String(n)
    }

    /// "12m 05s", "1h 03m", "now"
    static func countdown(to date: Date, now: Date = Date()) -> String {
        let s = Int(date.timeIntervalSince(now).rounded(.up))
        if s <= 0 { return "now" }
        let h = s / 3600, m = (s % 3600) / 60, sec = s % 60
        if h > 0 { return "\(h)h \(String(format: "%02d", m))m" }
        return "\(m)m \(String(format: "%02d", sec))s"
    }

    /// "now", "5m", "3h", "2d"
    static func age(_ date: Date, now: Date = Date()) -> String {
        let s = max(0, Int(now.timeIntervalSince(date)))
        if s < 60 { return "now" }
        if s < 3600 { return "\(s / 60)m" }
        if s < 86_400 { return "\(s / 3600)h" }
        return "\(s / 86_400)d"
    }

    static func score(_ x: Double) -> String { String(format: x >= 100 ? "%.0f" : "%.1f", x) }
}

enum Keychain {
    static let service = "com.capemount.tbb"

    static func set(_ value: String?, for key: String) {
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service, kSecAttrAccount as String: key]
        SecItemDelete(base as CFDictionary)
        guard let value, let data = value.data(using: .utf8) else { return }
        var add = base
        add[kSecValueData as String] = data
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }

    static func get(_ key: String) -> String? {
        let q: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                kSecAttrAccount as String: key, kSecReturnData as String: true, kSecMatchLimit as String: kSecMatchLimitOne]
        var out: AnyObject?
        guard SecItemCopyMatching(q as CFDictionary, &out) == errSecSuccess, let d = out as? Data else { return nil }
        return String(data: d, encoding: .utf8)
    }

    static func newToken() -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Last good state on disk, so the app opens instantly and works offline (read-only).
enum StateCache {
    static var url: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("tbb-cache", isDirectory: true)
    }

    static func save<T: Encodable>(_ value: T, name: String) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        if let data = try? JSONEncoder.api.encode(value) { try? data.write(to: url.appendingPathComponent(name), options: .atomic) }
    }

    static func load<T: Decodable>(_ type: T.Type, name: String) -> T? {
        guard let data = try? Data(contentsOf: url.appendingPathComponent(name)) else { return nil }
        return try? JSONDecoder.api.decode(T.self, from: data)
    }

    static func clear() { try? FileManager.default.removeItem(at: url) }
}

// MARK: - Keyboard

extension View {
    /// A "Done" button above the keyboard, and dragging the content down dismisses it.
    /// Multi-line fields use Return for new lines, so they need this to close the keyboard.
    func keyboardDismissable() -> some View {
        self
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { hideKeyboard() }
                        .bold()
                        .frame(minWidth: 44, minHeight: 44)
                }
            }
    }
}

@MainActor func hideKeyboard() {
    UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil)
}
