import Foundation

/// File locations. Everything lives in Application Support (not Documents) so
/// it is not exposed through the Files app, and is created with
/// `.completeUntilFirstUserAuthentication` protection: encrypted while the
/// device is locked after a reboot, but still writable when the screen locks
/// mid-match (a recording must not fail because the phone auto-locked).
enum AppPaths {
    static let protection: FileProtectionType = .completeUntilFirstUserAuthentication

    static var root: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("TactiQ", isDirectory: true)
    }

    static var database: URL { root.appendingPathComponent("tactiq.sqlite") }
    static var recordings: URL { root.appendingPathComponent("Recordings", isDirectory: true) }
    static var models: URL { root.appendingPathComponent("Models", isDirectory: true) }
    static var exports: URL { FileManager.default.temporaryDirectory.appendingPathComponent("Exports", isDirectory: true) }

    static func prepare() throws {
        let fm = FileManager.default
        for dir in [root, recordings, models] {
            try fm.createDirectory(at: dir, withIntermediateDirectories: true,
                                   attributes: [.protectionKey: protection])
            var url = dir
            var values = URLResourceValues()
            values.isExcludedFromBackup = (dir == models) // models can be re-imported
            try? url.setResourceValues(values)
        }
    }

    /// A new recording file URL, grouped by month: Recordings/2026-12/<uuid>.mov
    static func newRecordingURL(id: UUID, date: Date = Date()) throws -> (url: URL, relativePath: String) {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM"
        let folder = f.string(from: date)
        let dir = recordings.appendingPathComponent(folder, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: protection])
        let rel = "\(folder)/\(id.uuidString).mov"
        return (recordings.appendingPathComponent(rel), rel)
    }

    static func recordingURL(relativePath: String) -> URL {
        recordings.appendingPathComponent(relativePath)
    }

    static func freeDiskBytes() -> Int64 {
        let values = try? root.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey])
        return values?.volumeAvailableCapacityForImportantUsage ?? 0
    }
}
