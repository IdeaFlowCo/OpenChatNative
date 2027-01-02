import Foundation

/// A small record that only this device may hold: written whole or not at all, encrypted while locked, and never in a backup.
enum PrivateFile {
    enum Protection {
        /// Read and written also while the device is locked, after its first unlock.
        case afterFirstUnlock
        /// Can be replaced while locked, and read only while unlocked.
        case readUnlocked
        case unlockedOnly
    }
    static func write(_ value: some Encodable, to url: URL, _ protection: Protection) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        var options: Data.WritingOptions = [.atomic]
        #if !os(macOS)
        switch protection {
        case .afterFirstUnlock: options.insert(.completeFileProtectionUntilFirstUserAuthentication)
        case .readUnlocked: options.insert(.completeFileProtectionUnlessOpen)
        case .unlockedOnly: options.insert(.completeFileProtection)
        }
        #endif
        try JSONEncoder().encode(value).write(to: url, options: options)
        // Each write makes a new file, so it has to be said each time.
        var url = url, values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }
}
