import Foundation

/// The App's own diagnostics in ~/Library/Logs/ClairRoute/app.log. Callers pass fixed text and
/// error codes only; subscription addresses, node credentials and responses never go here.
enum AppLog {
    private static let lock = NSLock()
    private static let maximumBytes = 1_048_576
    private static var directory: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/ClairRoute", isDirectory: true)
    }

    static func describe(_ error: any Error) -> String {
        if let known = error as? SubscriptionError {
            switch known {
            case .transport(let code): return "network error \(code.rawValue)"
            case .httpStatus(let status): return "HTTP \(status)"
            case .invalidURL: return "invalid URL"
            case .responseTooLarge: return "response too large"
            case .invalidResponse: return "empty or invalid response"
            case .unsafeRedirect: return "unsafe redirect"
            case .staleRequest: return "subscription changed meanwhile"
            }
        }
        return String(describing: type(of: error))
    }

    static func removeAll() { try? FileManager.default.removeItem(at: directory) }

    static func write(_ message: String) {
        // Offline tests and the UI preview run without this bundle identifier and write nothing.
        guard Bundle.main.bundleIdentifier == "local.nano.ClairRoute" else { return }
        lock.lock(); defer { lock.unlock() }
        let files = FileManager.default
        let url = directory.appendingPathComponent("app.log")
        try? files.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        if let size = (try? files.attributesOfItem(atPath: url.path))?[.size] as? Int, size > maximumBytes {
            let old = directory.appendingPathComponent("app.log.1")
            try? files.removeItem(at: old); try? files.moveItem(at: url, to: old)
        }
        if !files.fileExists(atPath: url.path) {
            files.createFile(atPath: url.path, contents: nil, attributes: [.posixPermissions: 0o600])
        }
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        defer { try? handle.close() }
        _ = try? handle.seekToEnd()
        try? handle.write(contentsOf: Data((Date().ISO8601Format(.iso8601(timeZone: .current)) + " " + message + "\n").utf8))
    }
}
