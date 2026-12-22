import AppKit
import Foundation

/// Finds an installed application by spoken name without using a shell. Known bundle identifiers are
/// tried first, then installed `.app` bundles are matched by name (exact, then prefix, then contains).
public enum AppLocator {
    public static let knownBundleIDs: [String: String] = [
        "safari": "com.apple.Safari",
        "notes": "com.apple.Notes",
        "mail": "com.apple.mail",
        "messages": "com.apple.MobileSMS",
        "imessage": "com.apple.MobileSMS",
        "calendar": "com.apple.iCal",
        "reminders": "com.apple.reminders",
        "maps": "com.apple.Maps",
        "photos": "com.apple.Photos",
        "music": "com.apple.Music",
        "podcasts": "com.apple.podcasts",
        "tv": "com.apple.TV",
        "app store": "com.apple.AppStore",
        "appstore": "com.apple.AppStore",
        "system settings": "com.apple.systempreferences",
        "system preferences": "com.apple.systempreferences",
        "settings": "com.apple.systempreferences",
        "terminal": "com.apple.Terminal",
        "activity monitor": "com.apple.ActivityMonitor",
        "preview": "com.apple.Preview",
        "xcode": "com.apple.dt.Xcode",
        "finder": "com.apple.finder",
        "facetime": "com.apple.FaceTime",
        "phone": "com.apple.FaceTime",
        "calculator": "com.apple.calculator",
        "clock": "com.apple.clock",
        "weather": "com.apple.weather",
        "slack": "com.tinyspeck.slackmacgap",
        "discord": "com.hnc.Discord",
        "whatsapp": "net.whatsapp.WhatsApp",
        "telegram": "org.telegram.desktop",
        "signal": "org.whispersystems.signal-desktop",
        "spotify": "com.spotify.client",
        "zoom": "us.zoom.xos",
        "notion": "notion.id",
        "obsidian": "md.obsidian",
        "chrome": "com.google.Chrome",
        "google chrome": "com.google.Chrome",
        "firefox": "org.mozilla.firefox",
        "arc": "company.thebrowser.Browser",
        "brave": "com.brave.Browser",
        "edge": "com.microsoft.edgemac",
        "microsoft edge": "com.microsoft.edgemac",
        "visual studio code": "com.microsoft.VSCode",
        "vs code": "com.microsoft.VSCode",
        "vscode": "com.microsoft.VSCode",
        "cursor": "com.cursor.Cursor",
        "windsurf": "com.exafunction.windsurf",
        "word": "com.microsoft.Word",
        "microsoft word": "com.microsoft.Word",
        "excel": "com.microsoft.Excel",
        "microsoft excel": "com.microsoft.Excel",
        "powerpoint": "com.microsoft.Powerpoint",
        "outlook": "com.microsoft.Outlook",
        "microsoft outlook": "com.microsoft.Outlook",
        "teams": "com.microsoft.teams2",
        "microsoft teams": "com.microsoft.teams2",
        "wordpress": "com.automattic.wordpress",
    ]

    public static func normalize(_ name: String) -> String {
        var value = name.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        if value.hasSuffix(".app") {
            value = String(value.dropLast(4))
        }
        value = value.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Ranking for a candidate app name against the spoken query. Lower is better; nil is no match.
    public static func matchRank(candidate: String, query: String) -> Int? {
        let app = normalize(candidate)
        let wanted = normalize(query)
        guard !app.isEmpty, !wanted.isEmpty else { return nil }
        if app == wanted { return 0 }
        if app.hasPrefix(wanted + " ") || wanted.hasPrefix(app + " ") { return 1 }
        if app.hasPrefix(wanted) { return 2 }
        // Short queries (for example "ca") are too ambiguous for substring matching; skip those.
        if wanted.count >= 3, app.contains(wanted) { return 3 }
        return nil
    }

    /// Known bundle IDs for common spoken names, used by the default locator.
    public static func knownBundleID(for name: String) -> String? {
        knownBundleIDs[normalize(name)]
    }

    /// Finds an installed application.
    public static func findApp(named name: String) -> URL? {
        let normalized = normalize(name)
        guard normalized.count >= 2 else { return nil }
        let workspace = NSWorkspace.shared
        if let bundleID = knownBundleID(for: name),
           let url = workspace.urlForApplication(withBundleIdentifier: bundleID) {
            return url
        }
        // The user may have spoken an exact app name that isn't in the table.
        if let direct = workspace.urlForApplication(withBundleIdentifier: name), direct.pathExtension == "app" {
            return direct
        }
        return searchInstalledApplications(for: name)
    }

    public static func searchInstalledApplications(for name: String) -> URL? {
        let fm = FileManager.default
        let home = fm.homeDirectoryForCurrentUser
        var roots: [URL] = [
            URL(fileURLWithPath: "/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications", isDirectory: true),
            URL(fileURLWithPath: "/System/Applications/Utilities", isDirectory: true),
            URL(fileURLWithPath: "/Applications/Utilities", isDirectory: true),
            home.appendingPathComponent("Applications", isDirectory: true),
        ]
        if let extra = try? fm.contentsOfDirectory(at: URL(fileURLWithPath: "/Applications", isDirectory: true), includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) {
            for url in extra where url.pathExtension.lowercased() != "app" {
                let values = try? url.resourceValues(forKeys: [.isDirectoryKey])
                if values?.isDirectory == true {
                    roots.append(url)
                }
            }
        }

        var best: (rank: Int, nameLength: Int, url: URL)?
        for root in roots {
            guard let entries = try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for entry in entries where entry.pathExtension.lowercased() == "app" {
                let fileStem = entry.deletingPathExtension().lastPathComponent
                var names = [fileStem]
                if let bundle = Bundle(url: entry) {
                    if let display = bundle.object(forInfoDictionaryKey: "CFBundleDisplayName") as? String { names.append(display) }
                    if let bundleName = bundle.object(forInfoDictionaryKey: "CFBundleName") as? String { names.append(bundleName) }
                }
                var bestRank: Int?
                for candidate in names {
                    if let rank = matchRank(candidate: candidate, query: name) {
                        bestRank = min(bestRank ?? rank, rank)
                    }
                }
                guard let rank = bestRank else { continue }
                let candidate = (rank: rank, nameLength: fileStem.count, url: entry)
                if let current = best {
                    if candidate.rank < current.rank || (candidate.rank == current.rank && candidate.nameLength < current.nameLength) {
                        best = candidate
                    }
                } else {
                    best = candidate
                }
                if rank == 0 { return entry }
            }
        }
        return best?.url
    }
}

/// Pure URL builders for actions so they can be tested without launching apps.
public enum ActionURLs {
    public static func webSearch(_ query: String) -> URL? {
        let trimmed = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "https"
        components.host = "duckduckgo.com"
        components.path = "/"
        components.queryItems = [URLQueryItem(name: "q", value: trimmed)]
        return components.url
    }

    public static func shortcut(named name: String) -> URL? {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        var components = URLComponents()
        components.scheme = "shortcuts"
        components.host = "run-shortcut"
        components.queryItems = [URLQueryItem(name: "name", value: trimmed)]
        return components.url
    }
}
