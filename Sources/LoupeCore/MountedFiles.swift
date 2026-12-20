import Foundation

/// A mount snapshot is a routing hint. Revalidate the filesystem that actually
/// answered before trusting negative evidence, including a mount lost mid-scan.
struct MountedFiles: Sendable {
    private let points: [String: String]

    init() {
        var roots = [String: String]()
        for mount in ThumbnailStore.mounts() {
            let uuid = mount.local ? (try? URL(fileURLWithPath: mount.point, isDirectory: true)
                .resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString : nil
            let key = ThumbnailLocation.volumeKey(mountPoint: mount.point, mountFrom: mount.from,
                                                  isLocal: mount.local, volumeUUID: uuid)
            if roots[key] == nil { roots[key] = mount.point }
        }
        points = roots
    }

    func mounted(_ key: String) -> Bool { points[key] != nil }

    func isPresent(_ location: ThumbnailLocation) -> Bool? {
        missing(volume: location.volume, path: location.folder, names: [location.name])?.isEmpty
    }

    private func matches(_ path: String, volume: String, root: String) -> Bool {
        var fs = statfs()
        guard statfs(path, &fs) == 0 else { return false }
        let actual = ThumbnailLocation.string(from: &fs.f_mntonname)
        let local = fs.f_flags & UInt32(MNT_LOCAL) != 0
        // The startup volume and its firmlinked Data mount can have the same UUID.
        guard actual == root || (local && root == "/" && actual == "/System/Volumes/Data") else { return false }
        let uuid = local ? (try? URL(fileURLWithPath: actual, isDirectory: true)
            .resourceValues(forKeys: [.volumeUUIDStringKey]))?.volumeUUIDString : nil
        return ThumbnailLocation.volumeKey(mountPoint: actual, mountFrom: ThumbnailLocation.string(from: &fs.f_mntfromname),
                                           isLocal: local, volumeUUID: uuid) == volume
    }

    /// nil means inconclusive. Only a successful listing can prove absence.
    func missing(volume: String, path: String, names: [String], archiveDate: Double? = nil,
                 confirming: Bool = false) -> Set<String>? {
        // A mount point alone cannot distinguish two removable disks.
        guard !volume.hasPrefix("mnt:"), let root = points[volume], path.hasPrefix("/"), !path.split(separator: "/").contains(".."),
              !path.contains("\0"), names.allSatisfy({ !$0.contains("/") && !$0.contains("\0") && $0 != "." && $0 != ".." })
        else { return nil }
        let folder = root == "/" ? path : path == "/" ? root : root + path
        let url = URL(fileURLWithPath: folder, isDirectory: false)
        let remote = volume.hasPrefix("net:")
        var before = stat()
        if lstat(folder, &before) != 0 {
            guard errno == ENOENT, folder != root else { return nil }
            let parent = url.deletingLastPathComponent().path
            guard let siblings = Self.directory(parent), (!remote || !siblings.isEmpty),
                  !siblings.contains(url.lastPathComponent), matches(parent, volume: volume, root: root),
                  lstat(folder, &before) != 0, errno == ENOENT,
                  matches(parent, volume: volume, root: root) else { return nil }
            return Set(names)
        }
        let archive = before.st_mode & S_IFMT == S_IFREG && ArchivePath.hasArchiveExtension(url)
        guard archive || before.st_mode & S_IFMT == S_IFDIR else { return nil }
        // Unchanged archives only ever produce a keep decision on the fast path.
        if archive, !confirming, let archiveDate, FileStamp(before).modified.timeIntervalSinceReferenceDate == archiveDate {
            return []
        }
        guard let found = archive ? Self.archiveNames(url) : Self.directory(folder) else { return nil }
        let absent = Set(names).subtracting(found)
        guard !absent.isEmpty else { return [] }
        guard (!remote || !found.isEmpty), matches(folder, volume: volume, root: root) else { return nil }
        var after = stat()
        guard lstat(folder, &after) == 0, before.st_dev == after.st_dev, before.st_ino == after.st_ino,
              FileStamp(before) == FileStamp(after) else { return nil }
        if confirming && !archive {
            // Check only candidates. A case-only rename on an insensitive volume
            // and access failures must both preserve the row.
            let verified = absent.filter { name in
                var st = stat()
                return lstat(folder + "/" + name, &st) != 0 && errno == ENOENT
            }
            guard matches(folder, volume: volume, root: root) else { return nil }
            return verified
        }
        return absent
    }

    private static func directory(_ path: String) -> Set<String>? {
        guard let dir = opendir(path) else { return nil }
        defer { closedir(dir) }
        var result = Set<String>()
        while true {
            errno = 0
            guard let entry = readdir(dir) else { return errno == 0 ? result : nil }
            guard let name = withUnsafeBytes(of: &entry.pointee.d_name, { raw in
                String(bytes: raw.prefix { $0 != 0 }, encoding: .utf8)
            }) else { return nil }
            if name != "." && name != ".." { result.insert(name) }
        }
    }

    private static func archiveNames(_ url: URL) -> Set<String>? {
        guard let entries = try? ArchiveReader().entries(of: url) else { return nil }
        return Set(entries.map(\.url.lastPathComponent))
    }

    static func names(in folder: String) -> Set<String>? {
        let url = URL(fileURLWithPath: folder, isDirectory: false)
        var st = stat()
        guard lstat(folder, &st) == 0 else { return nil }
        if st.st_mode & S_IFMT == S_IFREG, ArchivePath.hasArchiveExtension(url) { return archiveNames(url) }
        return directory(folder)
    }
}
