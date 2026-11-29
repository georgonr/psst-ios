// PSST (L2-D): files of the psst lab tools live in Application Support/psst-tools with complete Data Protection
// (unreadable while the phone is locked) and are excluded from iCloud / iTunes backups — they hold decrypted text.
import Foundation

public enum ProtectedStorage {
    /// Application Support/psst-tools (created on demand, protection `.complete`, excluded from backups).
    public static func directory(fileManager: FileManager = .default) throws -> URL {
        let base = try fileManager.url(for: .applicationSupportDirectory, in: .userDomainMask, appropriateFor: nil, create: true)
        return try prepare(base.appendingPathComponent("psst-tools", isDirectory: true), fileManager: fileManager)
    }

    /// Creates `url` as a directory with complete protection (new files inside inherit the class on iOS) and
    /// excludes it from backups.
    @discardableResult
    public static func prepare(_ url: URL, fileManager: FileManager = .default) throws -> URL {
        var url = url
        if !fileManager.fileExists(atPath: url.path) {
            try fileManager.createDirectory(at: url, withIntermediateDirectories: true,
                                            attributes: protectionAttributes)
        }
        protect(url, fileManager: fileManager)
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
        return url
    }

    /// Sets complete protection on an existing file / directory (no-op where Data Protection doesn't exist).
    public static func protect(_ url: URL, fileManager: FileManager = .default) {
        #if os(iOS)
        if let protectionAttributes {
            try? fileManager.setAttributes(protectionAttributes, ofItemAtPath: url.path)
        }
        #endif
        var url = url
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? url.setResourceValues(values)
    }

    /// Atomic write with complete file protection, excluded from backups.
    public static func write(_ data: Data, to url: URL) throws {
        #if os(iOS)
        try data.write(to: url, options: [.atomic, .completeFileProtection])
        #else
        try data.write(to: url, options: [.atomic])
        #endif
        protect(url)
    }

    private static var protectionAttributes: [FileAttributeKey: Any]? {
        #if os(iOS)
        [.protectionKey: FileProtectionType.complete]
        #else
        nil
        #endif
    }

    /// A file name safe for any account ID (hex SHA-like digest of the string).
    public static func accountFileStem(_ accountID: String) -> String {
        // FNV-1a 64-bit: stable across launches (unlike Hasher), enough to separate accounts on one phone.
        var hash: UInt64 = 0xcbf29ce484222325
        for byte in accountID.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 0x100000001b3
        }
        return String(format: "%016llx", hash)
    }
}
