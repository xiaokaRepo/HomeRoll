import SwiftUI

/// Hinweis auf eine neue Version (GitHub #76): liest die SideStore-Quelle im Repo (dieselbe Datei, die SideStore/AltStore
/// nutzen) und vergleicht mit der installierten Version. Höchstens alle 12 Stunden, abschaltbar in den Einstellungen.
@MainActor @Observable
final class UpdateCheck {
    static let shared = UpdateCheck()
    struct Release: Equatable { let version: String; let notes: String }
    var available: Release?

    static let page = URL(string: "https://github.com/silentprovider423/HomeRoll/releases/latest")!
    private static let source = URL(string: "https://raw.githubusercontent.com/silentprovider423/HomeRoll/main/sidestore.json")!

    static var enabled: Bool {
        get { UserDefaults.standard.bool(forKey: "updates.check") }
        set { UserDefaults.standard.set(newValue, forKey: "updates.check") }
    }

    func run(force: Bool = false) async {
        // nur die veröffentlichte App (eigene Builds mit anderer Kennung fragen nicht)
        guard Bundle.main.bundleIdentifier == "org.homeroll.app", Self.enabled else { return }
        let d = UserDefaults.standard
        if !force, let last = d.object(forKey: "updates.lastCheck") as? Date, Date().timeIntervalSince(last) < 12 * 3600 { return }
        guard let (data, _) = try? await URLSession.shared.data(from: Self.source),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let app = (json["apps"] as? [[String: Any]])?.first,
              let newest = (app["versions"] as? [[String: Any]])?.first,
              let version = newest["version"] as? String else { return }
        d.set(Date(), forKey: "updates.lastCheck")
        let installed = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "0"
        guard Self.isNewer(version, than: installed), d.string(forKey: "updates.skipped") != version else { return }
        available = Release(version: version, notes: newest["localizedDescription"] as? String ?? "")
    }

    func skip() {
        if let v = available?.version { UserDefaults.standard.set(v, forKey: "updates.skipped") }
        available = nil
    }

    /// 1.0.10 > 1.0.9 (Zahlen, nicht Text)
    nonisolated static func isNewer(_ a: String, than b: String) -> Bool {
        let x = a.split(separator: ".").map { Int($0) ?? 0 }, y = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        return false
    }

    /// Erste Zeilen der Versionshinweise ohne Markdown-Zeichen (für den Hinweis)
    static func summary(_ notes: String) -> String {
        notes.split(separator: "\n").map { $0.replacingOccurrences(of: "**", with: "").replacingOccurrences(of: "## ", with: "") }
            .filter { !$0.trimmingCharacters(in: .whitespaces).isEmpty }.prefix(4).joined(separator: "\n")
    }
}
