import CArchive
import CUnarr
import Darwin
import Foundation

/// Read-only RAR4/5 decoding. libarchive borrows the open file and streams through the
/// same ranged I/O and cancellation hook as ZIP. No member is extracted to disk.
enum RarArchive {
    struct Member {
        let name: String
        let size: Int
    }

    private final class Input {
        let fd: Int32
        let length: Int
        let io: ArchiveReader.IO
        let capacity = 128 * 1024
        let buffer: UnsafeMutableRawPointer
        var offset = 0
        var error: Error?

        init(fd: Int32, length: Int, io: ArchiveReader.IO) {
            self.fd = fd
            self.length = length
            self.io = io
            buffer = .allocate(byteCount: capacity, alignment: 16)
        }

        deinit { buffer.deallocate() }

        func fill(_ result: UnsafeMutablePointer<UnsafeRawPointer?>) -> Int {
            do {
                try io.step()
                let count = min(capacity, length - offset)
                guard count > 0 else { return 0 }
                var n: Int
                repeat { n = io.pread(fd, buffer, count, offset) } while n < 0 && errno == EINTR
                guard n >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
                guard n > 0 else { throw ArchiveError.damaged }
                result.pointee = UnsafeRawPointer(buffer)
                offset += n
                return n
            } catch {
                self.error = error
                return -1
            }
        }
    }

    private static func scan(fd: Int32, length: Int, io: ArchiveReader.IO,
                             visit: (Member, OpaquePointer, OpaquePointer) throws -> Bool) throws {
        guard let reader = archive_read_new() else { throw ArchiveError.damaged }
        defer { archive_read_free(reader) }
        let input = Input(fd: fd, length: length, io: io)
        // libarchive converts Unicode pathnames using this thread's C locale. SwiftPM
        // tools and some launch contexts start with the ASCII C locale.
        guard let locale = newlocale(LC_CTYPE_MASK, "en_US.UTF-8", nil) else { throw ArchiveError.damaged }
        let previous = uselocale(locale)
        defer { uselocale(previous); freelocale(locale) }
        try withExtendedLifetime(input) {
            guard archive_read_support_format_rar(reader) == LOUPE_ARCHIVE_OK,
                  archive_read_support_format_rar5(reader) == LOUPE_ARCHIVE_OK else { throw ArchiveError.damaged }
            let status = archive_read_open2(reader, Unmanaged.passUnretained(input).toOpaque(), nil, { _, ctx, result in
                Unmanaged<Input>.fromOpaque(ctx!).takeUnretainedValue().fill(result!)
            }, { _, ctx, request in
                let input = Unmanaged<Input>.fromOpaque(ctx!).takeUnretainedValue()
                let skipped = min(max(0, request), Int64(input.length - input.offset))
                input.offset += Int(skipped)
                return skipped
            }, nil)
            guard status == LOUPE_ARCHIVE_OK else { throw input.error ?? failure(reader) }
            while true {
                try io.step()
                var header: OpaquePointer?
                let status = archive_read_next_header(reader, &header)
                if status == LOUPE_ARCHIVE_EOF { return }
                guard status == LOUPE_ARCHIVE_OK, let header else { throw input.error ?? failure(reader) }
                guard archive_entry_filetype(header) == S_IFREG, archive_entry_hardlink(header) == nil,
                      let path = archive_entry_pathname_utf8(header), let name = String(validatingCString: path) else { continue }
                let size = archive_entry_size(header)
                guard size >= 0 else { throw ArchiveError.damaged }
                do {
                    if try visit(Member(name: name, size: Int(size)), reader, header) { return }
                } catch {
                    throw input.error ?? error
                }
            }
        }
    }

    private static func failure(_ archive: OpaquePointer) -> Error {
        guard let message = archive_error_string(archive).map({ String(cString: $0) }) else { return ArchiveError.damaged }
        if message.localizedCaseInsensitiveContains("encrypt") || message.localizedCaseInsensitiveContains("passphrase") {
            return ArchiveError.encrypted
        }
        return ArchiveError.rar(message)
    }

    // libarchive handles independent RAR4 entries and solid RAR5. Solid RAR4
    // needs the preceding entries' dictionary, which libunarr retains between reads.
    private static func isSolidRAR4(fd: Int32, length: Int, io: ArchiveReader.IO) throws -> Bool {
        guard length >= 12 else { return false }
        let header = try io.read(fd, at: 0, count: 12)
        return header.starts(with: [0x52, 0x61, 0x72, 0x21, 0x1a, 0x07, 0x00])
            && header[9] == 0x73 && header[10] & 0x08 != 0
    }

    private static func scanSolidRAR4(fd: Int32, io: ArchiveReader.IO,
                                      visit: (Member, OpaquePointer) throws -> Bool) throws {
        guard let stream = ar_open_file("/dev/fd/\(fd)") else { throw ArchiveError.damaged }
        defer { ar_close(stream) }
        guard let archive = ar_open_rar_archive(stream) else { throw ArchiveError.damaged }
        defer { ar_close_archive(archive) }
        while ar_parse_entry(archive) {
            try io.step()
            guard let path = ar_entry_get_name(archive), let name = String(validatingCString: path) else {
                throw ArchiveError.damaged
            }
            let member = Member(name: name.replacingOccurrences(of: "\\", with: "/"), size: ar_entry_get_size(archive))
            if try visit(member, archive) { return }
        }
        guard ar_at_eof(archive) else { throw ArchiveError.damaged }
    }

    static func members(fd: Int32, length: Int, io: ArchiveReader.IO) throws -> [Member] {
        var members: [Member] = []
        var nameBytes = 0
        func add(_ member: Member) throws -> Bool {
            nameBytes += member.name.utf8.count
            guard members.count < 65536, nameBytes <= 16 << 20 else { throw ArchiveError.damaged }
            members.append(member)
            return false
        }
        if try isSolidRAR4(fd: fd, length: length, io: io) {
            try scanSolidRAR4(fd: fd, io: io) { member, _ in try add(member) }
        } else {
            try scan(fd: fd, length: length, io: io) { member, _, _ in try add(member) }
        }
        return members
    }

    static func read(_ name: String, fd: Int32, length: Int, io: ArchiveReader.IO) throws -> Data {
        var result: Data?
        if try isSolidRAR4(fd: fd, length: length, io: io) {
            var buffer = [UInt8](repeating: 0, count: 128 * 1024)
            try scanSolidRAR4(fd: fd, io: io) { member, archive in
                guard (0...ZipDirectory.sizeLimit).contains(member.size) else { throw ArchiveError.damaged }
                let wanted = member.name == name
                var data = Data()
                var remaining = member.size
                while remaining > 0 {
                    try io.step()
                    let count = min(buffer.count, remaining)
                    guard ar_entry_uncompress(archive, &buffer, count) else { throw ArchiveError.damaged }
                    if wanted { data.append(contentsOf: buffer.prefix(count)) }
                    remaining -= count
                }
                if wanted { result = data }
                return wanted
            }
            guard let result else { throw ArchiveError.entryNotFound }
            return result
        }
        try scan(fd: fd, length: length, io: io) { member, reader, header in
            guard member.name == name else { return false }
            guard archive_entry_is_encrypted(header) == 0 else { throw ArchiveError.encrypted }
            guard member.size <= ZipDirectory.sizeLimit else { throw ArchiveError.damaged }
            var data = Data()
            var buffer = [UInt8](repeating: 0, count: 128 * 1024)
            while true {
                try io.step()
                let n = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
                guard n >= 0 else { throw failure(reader) }
                if n == 0 { break }
                guard n <= member.size - data.count else { throw ArchiveError.damaged }
                data.append(contentsOf: buffer.prefix(n))
            }
            guard data.count == member.size else { throw ArchiveError.damaged }
            result = data
            return true
        }
        guard let result else { throw ArchiveError.entryNotFound }
        return result
    }
}
