import Foundation
import WorkoutDomain

/// The app owns the Files permission, coordination and handle lifetime.
/// Do not trust the provider's file size. Read at most one extra byte to
/// distinguish a file exactly at the limit from a longer one.
public enum BackupReader {
    public static func read(_ file: FileHandle) throws -> Data {
        try read(file, limit: BackupRules.maxFileBytes)
    }

    static func read(_ file: FileHandle, limit: Int) throws -> Data {
        var data = Data()
        while true {
            try Task.checkCancellation()
            let remaining = limit - data.count
            guard let chunk = try file.read(upToCount: min(64 * 1024, remaining + 1)), !chunk.isEmpty
            else { return data }
            guard chunk.count <= remaining else { throw PhoneBackupError.fileTooLarge }
            data.append(chunk)
        }
    }
}
