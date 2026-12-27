import CArchive
import Darwin
import Foundation

/// macOS libarchive can return success for damaged stored RAR entries.
/// Read the data CRC from the header that libarchive just consumed. Never
/// seek its stream, decode the payload here or use a size from this helper
/// to allocate memory. RAR5 can legitimately omit a file CRC.
enum RARChecksum {
    private struct Invalid: LocalizedError {
        var errorDescription: String? { "Couldn’t verify the RAR header. Use a complete, single-volume archive." }
    }

    static func expected(_ reader: OpaquePointer, fd: Int32) throws -> Int64? {
        let format = archive_format(reader)
        guard format == ARCHIVE_FORMAT_RAR || format == ARCHIVE_FORMAT_RAR_V5 else { return nil }
        let modern = format == ARCHIVE_FORMAT_RAR_V5
        var start = archive_read_header_position(reader)
        let end = archive_filter_bytes(reader, -1)
        if start == 0 { start = modern ? 8 : 7 } // archive signature
        guard start > 0 else { throw Invalid() }

        // Main and service blocks may precede the file header. Visit only the
        // fixed-size prefix needed for lengths, flags and the optional CRC.
        for _ in 0..<128 where start < end {
            var block = try Prefix(fd: fd, start: start, end: end)
            let headerSize: Int64
            let dataSize: Int64
            if modern {
                // https://www.rarlab.com/technote.htm#filehead
                _ = try block.fixed(4)
                let length = try block.variable()
                guard length <= 2_097_152 else { throw Invalid() }
                headerSize = length + Int64(block.position)
                let type = try block.variable()
                let flags = try block.variable()
                if flags & 1 != 0 { _ = try block.variable() }
                dataSize = flags & 2 == 0 ? 0 : try block.variable()
                if type == 2 {
                    guard headerSize == end - start, flags & 0x18 == 0 else { throw Invalid() }
                    let fileFlags = try block.variable()
                    guard fileFlags & 4 != 0 else { return nil }
                    _ = try block.variable() // unpacked size
                    _ = try block.variable() // attributes
                    if fileFlags & 2 != 0 { _ = try block.fixed(4) }
                    return try block.fixed(4)
                }
            } else {
                _ = try block.fixed(2)
                let type = try block.fixed(1)
                let flags = try block.fixed(2)
                headerSize = try block.fixed(2)
                dataSize = flags & 0x8000 == 0 ? 0 : try block.fixed(4)
                if type == 0x74 {
                    guard headerSize == end - start, flags & 0x8003 == 0x8000 else { throw Invalid() }
                    _ = try block.fixed(5) // unpacked size and host OS
                    return try block.fixed(4)
                }
            }
            guard headerSize >= block.position, headerSize <= end - start,
                  dataSize <= end - start - headerSize else { throw Invalid() }
            start += headerSize + dataSize
        }
        throw Invalid()
    }

    private struct Prefix {
        let bytes: [UInt8]
        var position = 0

        init(fd: Int32, start: Int64, end: Int64) throws {
            let count = Int(min(128, end - start))
            var buffer = [UInt8](repeating: 0, count: count)
            guard pread(fd, &buffer, count, start) == count else { throw Invalid() }
            bytes = buffer
        }

        mutating func fixed(_ width: Int) throws -> Int64 {
            guard position + width <= bytes.count else { throw Invalid() }
            var result: Int64 = 0
            for shift in 0..<width {
                result |= Int64(bytes[position]) << (shift * 8)
                position += 1
            }
            return result
        }

        mutating func variable() throws -> Int64 {
            var result: Int64 = 0
            for shift in stride(from: 0, to: 63, by: 7) {
                let value = try fixed(1)
                result |= (value & 0x7f) << shift
                if value & 0x80 == 0 { return result }
            }
            throw Invalid()
        }
    }
}
