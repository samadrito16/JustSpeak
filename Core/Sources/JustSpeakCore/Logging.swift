import Foundation
import os

public enum Log {
    public static let app = Logger(subsystem: "com.justspeak.app", category: "app")
    public static let audio = Logger(subsystem: "com.justspeak.app", category: "audio")
    public static let speech = Logger(subsystem: "com.justspeak.app", category: "speech")
    public static let pipeline = Logger(subsystem: "com.justspeak.app", category: "pipeline")
    public static let insert = Logger(subsystem: "com.justspeak.app", category: "insert")
    public static let context = Logger(subsystem: "com.justspeak.app", category: "context")
    public static let actions = Logger(subsystem: "com.justspeak.app", category: "actions")
    public static let store = Logger(subsystem: "com.justspeak.app", category: "store")
    public static let bench = Logger(subsystem: "com.justspeak.app", category: "bench")
}

public enum AppPaths {
    public static var supportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSHomeDirectory()).appendingPathComponent("Library/Application Support")
        return base.appendingPathComponent("JustSpeak", isDirectory: true)
    }

    public static var audioDirectory: URL {
        supportDirectory.appendingPathComponent("Audio", isDirectory: true)
    }

    public static var databaseURL: URL {
        supportDirectory.appendingPathComponent("justspeak.sqlite")
    }

    public static func ensureDirectories() throws {
        try FileManager.default.createDirectory(at: audioDirectory, withIntermediateDirectories: true)
    }
}
