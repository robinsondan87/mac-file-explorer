import Foundation

protocol PreviewFile: AnyObject {
    var file: URL { get }
}

extension ArchivePreview: PreviewFile {}

/// Assigning a File Provider or network URL to QLPreviewView can synchronously
/// contact the provider. Only pass the view a private, size-limited local copy.
final class LocalPreview: PreviewFile {
    static let limit: Int64 = 64 * 1024 * 1024
    let file: URL
    private let directory: URL

    init(_ item: FileItem) throws {
        guard item.canReadForPreview else { throw CocoaError(.fileReadNoPermission) }
        let descriptor = open(item.url.path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW)
        guard descriptor >= 0 else { throw CocoaError(.fileReadUnknown) }
        let handle = FileHandle(fileDescriptor: descriptor, closeOnDealloc: true)
        defer { try? handle.close() }
        var info = stat()
        guard fstat(descriptor, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_flags & UInt32(SF_DATALESS) == 0, info.st_size <= Self.limit,
              let data = try handle.read(upToCount: Int(Self.limit) + 1), data.count == info.st_size
        else { throw CocoaError(.fileReadUnknown) }
        let fm = FileManager.default
        let tmp = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: tmp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        directory = tmp
        file = tmp.appendingPathComponent(item.url.lastPathComponent, isDirectory: false)
        do { try data.write(to: file, options: .withoutOverwriting) }
        catch {
            try? fm.removeItem(at: tmp)
            throw error
        }
    }

    deinit {
        let tmp = directory
        DispatchQueue.global(qos: .utility).async { try? FileManager.default.removeItem(at: tmp) }
    }
}
