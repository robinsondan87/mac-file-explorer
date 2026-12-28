import Darwin
import Foundation

/// One client handles one foreground operation, possibly in multiple batches.
/// Cancellation is the only cross-thread mutation. No shell, no password UI,
/// no persistent connection or batch file on disk.
final class SFTPClient: @unchecked Sendable {
    private let lock = NSLock()
    private var cancelled = false
    private var process: Process?

    func cancel() {
        lock.lock()
        cancelled = true
        if let process, process.isRunning { process.terminate() }
        lock.unlock()
    }

    private func checkCancellation() throws {
        lock.lock()
        defer { lock.unlock() }
        if cancelled { throw SFTPProblem.cancelled }
    }

    func list(_ address: SFTPAddress) throws -> SFTPListing {
        let output = try run(address, "@pwd\n@ls -lan", fallback: .listing)
        return try SFTPListing(output, address: address)
    }

    /// A download is first written to a private folder on the destination
    /// volume. Even a concurrent creator cannot be overwritten on publication.
    func download(_ item: SFTPEntry, at address: SFTPAddress, into folder: URL) throws -> URL {
        guard address.path != nil, item.kind == .file, item.supported, folder.isFileURL else { throw SFTPProblem.unsafeFile }
        try checkCancellation()
        let stage = try LocalStage(in: folder)
        defer { stage.clean() }
        try run(address, "@get \"./\(item.name)\" \"./payload\"", local: stage.directory, fallback: .unavailable)
        try checkCancellation()
        let payload = stage.payload
        var info = stat()
        guard stage.intact, lstat(payload.path, &info) == 0, info.st_mode & S_IFMT == S_IFREG,
              info.st_size == item.size else { throw SFTPProblem.changed }
        // Do not inherit remote executable or special permission bits.
        guard chmod(payload.path, 0o600) == 0 else { throw SFTPProblem.local }
        let name = Files.uniqueName(item.name, in: folder)
        let target = folder.appendingPathComponent(name, isDirectory: false)
        do { try Files.moveExclusive(payload, to: target) }
        catch { throw SFTPProblem.local }
        return target
    }

    /// Never put directly onto a user's path. Upload to a private, unique
    /// directory, then publish with a non-replacing hard link. A server
    /// without the OpenSSH hardlink extension fails safely.
    func upload(_ file: URL, named name: String, to address: SFTPAddress) throws {
        guard address.path != nil, SFTPAddress.validName(name) else { throw SFTPProblem.name }
        guard file.isFileURL else { throw SFTPProblem.unsafeFile }
        try checkCancellation()
        let local = try LocalStage(in: FileManager.default.temporaryDirectory)
        defer { local.clean() }
        try local.snapshot(file, check: checkCancellation)
        let remote = "./.explorer-upload-" + UUID().uuidString
        try run(address, "@mkdir \"\(remote)\"", fallback: .denied)
        let outcome = Result {
            // The user-selected path never enters the sftp command language.
            try run(address, "@chmod 0700 \"\(remote)\"\n@put \"./payload\" \"\(remote)/payload\"\n@ln \"\(remote)/payload\" \"./\(name)\"",
                    local: local.directory, fallback: .publish)
        }
        // Cleanup must still run after Cancel. Only remove our staged path,
        // never any existing file at the user's requested destination.
        do { try SFTPClient().run(address, "@-rm \"\(remote)/payload\"\n@rmdir \"\(remote)\"", fallback: .cleanup) }
        catch { throw SFTPProblem.cleanup }
        _ = try outcome.get()
    }

    private struct LocalStage {
        let directory: URL
        let identity: FileIdentity
        var payload: URL { directory.appendingPathComponent("payload", isDirectory: false) }
        var intact: Bool {
            var info = stat()
            return lstat(directory.path, &info) == 0 && FileIdentity(info) == identity && info.st_mode & S_IFMT == S_IFDIR
        }
        init(in folder: URL) throws {
            directory = folder.appendingPathComponent(".explorer-sftp-" + UUID().uuidString, isDirectory: true)
            var info = stat()
            guard mkdir(directory.path, 0o700) == 0, lstat(directory.path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR
            else { throw SFTPProblem.local }
            identity = FileIdentity(info)
        }
        func clean() { if intact { try? FileManager.default.removeItem(at: directory) } }

        /// Bind the upload to one open file, never a symlink substituted at
        /// its old path. Staging also keeps local special characters literal.
        func snapshot(_ file: URL, check: () throws -> Void) throws {
            var before = stat(), after = stat()
            guard lstat(file.path, &before) == 0, before.st_mode & S_IFMT == S_IFREG else { throw SFTPProblem.unsafeFile }
            let input = open(file.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
            guard input >= 0 else { throw SFTPProblem.local }
            let source = FileHandle(fileDescriptor: input, closeOnDealloc: true)
            defer { try? source.close() }
            guard fstat(input, &after) == 0, FileIdentity(after) == FileIdentity(before) else { throw SFTPProblem.changed }
            let output = open(payload.path, O_WRONLY | O_CREAT | O_EXCL | O_CLOEXEC, 0o600)
            guard output >= 0 else { throw SFTPProblem.local }
            let target = FileHandle(fileDescriptor: output, closeOnDealloc: true)
            defer { try? target.close() }
            var written: Int64 = 0
            while let data = try source.read(upToCount: 1024 * 1024), !data.isEmpty {
                try check()
                written += Int64(data.count)
                guard written <= before.st_size else { throw SFTPProblem.changed }
                try target.write(contentsOf: data)
            }
            guard fstat(input, &after) == 0, written == before.st_size, after.st_size == before.st_size,
                  after.st_mtimespec.tv_sec == before.st_mtimespec.tv_sec,
                  after.st_mtimespec.tv_nsec == before.st_mtimespec.tv_nsec else { throw SFTPProblem.changed }
        }
    }

    /// A reader retains only a bounded prefix and then discards excess data
    /// while draining the pipe. Each instance has exactly one writer.
    private final class Reader: @unchecked Sendable {
        let pipe = Pipe()
        private(set) var data = Data()
        private(set) var overflow = false
        func read(limit: Int, stop: (() -> Void)? = nil) {
            do {
                let source = pipe.fileHandleForReading
                while let piece = try source.read(upToCount: 64 * 1024), !piece.isEmpty {
                    if overflow { continue }
                    if data.count + piece.count > limit { overflow = true; stop?() }
                    else { data.append(piece) }
                }
            } catch { overflow = true; stop?() }
        }
    }

    @discardableResult
    private func run(_ address: SFTPAddress, _ commands: String, local: URL? = nil, fallback: SFTPProblem) throws -> Data {
        let task = Process(), input = Pipe(), output = Reader(), diagnostic = Reader()
        task.executableURL = URL(fileURLWithPath: "/usr/bin/sftp")
        task.arguments = address.arguments
        // Preserve the SSH agent and normal config discovery, without handing
        // unrelated app or shell credentials to the subprocess.
        let inherited = ["HOME", "USER", "LOGNAME", "SSH_AUTH_SOCK", "TMPDIR", "PATH"]
        var environment = ProcessInfo.processInfo.environment.filter { inherited.contains($0.key) }
        environment["LC_ALL"] = "en_US.UTF-8"
        environment["SSH_ASKPASS_REQUIRE"] = "never"
        task.environment = environment
        if let local { task.currentDirectoryURL = local }
        task.standardInput = input
        task.standardOutput = output.pipe
        task.standardError = diagnostic.pipe

        lock.lock()
        if cancelled { lock.unlock(); throw SFTPProblem.cancelled }
        do { try task.run() }
        catch { lock.unlock(); throw SFTPProblem.connection }
        process = task
        lock.unlock()
        defer {
            lock.lock()
            process = nil
            lock.unlock()
        }
        // Drain stderr separately. A login banner must not turn into a file
        // entry, and a full diagnostics pipe must not block stdout.
        let group = DispatchGroup()
        DispatchQueue.global(qos: .utility).async(group: group) { diagnostic.read(limit: 64 * 1024) }
        let writer = input.fileHandleForWriting
        _ = fcntl(writer.fileDescriptor, F_SETNOSIGPIPE, 1)
        let batch = address.changeDirectory + commands + "\n@quit\n"
        var sent = false
        do { try writer.write(contentsOf: Data(batch.utf8)); sent = true }
        catch { if task.isRunning { task.terminate() } }
        try? writer.close()
        output.read(limit: 16 * 1024 * 1024) { if task.isRunning { task.terminate() } }
        task.waitUntilExit()
        group.wait()
        try checkCancellation()
        guard !output.overflow else { throw SFTPProblem.tooLarge }
        guard sent, task.terminationStatus == 0 else {
            throw SFTPProblem.classify(String(decoding: diagnostic.data, as: UTF8.self), fallback: fallback)
        }
        return output.data
    }
}
