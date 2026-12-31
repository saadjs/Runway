import Foundation
import Synchronization

/// Reuse parsed credentials until the file is edited, replaced, or removed.
/// stat follows symlinks and detects atomic replacements even with identical timestamps.
final class CredentialFileCache<Value: Sendable>: Sendable {
    private let cache = Mutex<(version: Version, value: Value)?>(nil)

    func load(at url: URL, parse: (Data) -> Value?) -> Value? {
        cache.withLock { entry in
            guard let version = Version(url) else {
                entry = nil
                return nil
            }
            if let entry, entry.version == version { return entry.value }
            entry = nil
            guard let data = try? Data(contentsOf: url), let value = parse(data) else { return nil }
            entry = (version, value)
            return value
        }
    }

    private struct Version: Equatable {
        let device: dev_t
        let inode: ino_t
        let size: off_t
        let modified: time_t
        let modifiedNanos: Int
        let changed: time_t
        let changedNanos: Int

        init?(_ url: URL) {
            var info = stat()
            guard stat(url.path, &info) == 0 else { return nil }
            device = info.st_dev
            inode = info.st_ino
            size = info.st_size
            modified = info.st_mtimespec.tv_sec
            modifiedNanos = info.st_mtimespec.tv_nsec
            changed = info.st_ctimespec.tv_sec
            changedNanos = info.st_ctimespec.tv_nsec
        }
    }
}
