import Foundation

struct ProfileConfig: Decodable {
    var title: String = "GhostBox"
    var subtitle: String = "VLESS · REALITY"
    var sshHost: String = "svp"
    var quotaGB: Int64 = 1000
    var defaultResetDay: Int = 1
    var loonNodeName: String? = nil
    var consoleURL: String? = nil
    var deviceLabels: [String: String] = [
        "mac": "Primary Mac",
        "iphone": "iPhone",
        "work": "Work Laptop",
        "android": "Android Phone",
    ]

    var quotaBytes: Int64 { max(1, quotaGB) * 1_000_000_000 }

    var validatedConsoleURL: URL? {
        guard let raw = consoleURL?.trimmingCharacters(in: .whitespacesAndNewlines),
              !raw.isEmpty,
              let url = URL(string: raw),
              url.scheme?.lowercased() == "https",
              let host = url.host,
              !host.isEmpty else { return nil }
        return url
    }

    static var panelFolder: URL {
        if let env = ProcessInfo.processInfo.environment["SVP_PANEL_DIR"], !env.isEmpty {
            return URL(fileURLWithPath: (env as NSString).expandingTildeInPath)
        }
        return FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent(".ssh/svp-monitor/panel")
    }

    static func load(from folder: URL = panelFolder) -> ProfileConfig {
        let file = folder.appendingPathComponent("profile.json")
        guard let data = try? Data(contentsOf: file),
              let decoded = try? JSONDecoder().decode(ProfileConfig.self, from: data) else {
            return ProfileConfig()
        }
        return decoded
    }
}
