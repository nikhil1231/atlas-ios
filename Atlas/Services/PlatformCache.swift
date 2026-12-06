import Foundation

/// The last good Today, dashboard, item and calendar reads, as Atlas sent them, so the app opens on a whole page
/// rather than filling in a section at a time. Kept beside the activity cache (cleared with it when the account
/// changes), out of backups and protected until first unlock.
enum PlatformCache {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("NoodleState", isDirectory: true)
    }
    private static func file(_ scope: String) -> URL { directory.appendingPathComponent("platform-" + scope + ".json") }

    static func load(scope: String) -> [String: JSONValue]? {
        guard let data = try? Data(contentsOf: file(scope)), data.count <= 16 * 1024 * 1024 else { return nil }
        return try? JSONDecoder().decode([String: JSONValue].self, from: data)
    }

    static func save(_ value: [String: JSONValue], scope: String) {
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            var url = directory
            var values = URLResourceValues(); values.isExcludedFromBackup = true
            try url.setResourceValues(values)
            try JSONEncoder().encode(value).write(to: file(scope), options: [.atomic, .completeFileProtectionUntilFirstUserAuthentication])
        } catch {}
    }
}
