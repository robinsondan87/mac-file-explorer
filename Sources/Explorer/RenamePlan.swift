import Foundation

struct RenameProblem: LocalizedError {
    var errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct RenameSource {
    let item: FileItem
    private let identity: FileIdentity
    private let parent: FileIdentity
    private let caseSensitive: Bool
    private let folder: URL

    init(_ item: FileItem) throws {
        try Files.validateSource(item.url)
        guard item.url.lastPathComponent == item.name else { throw RenameProblem("Select the item again.") }
        folder = item.url.deletingLastPathComponent()
        var entry = stat(), directory = stat()
        guard lstat(item.url.path, &entry) == 0, stat(folder.path, &directory) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        self.item = item
        identity = FileIdentity(entry)
        parent = FileIdentity(directory)
        caseSensitive = (try? folder.resourceValues(forKeys: [.volumeSupportsCaseSensitiveNamesKey])
            .volumeSupportsCaseSensitiveNames) ?? false
    }

    var stem: String {
        let name = item.name as NSString
        return item.isFolder || name.pathExtension.isEmpty ? item.name : name.deletingPathExtension
    }

    var suffix: String { String(item.name.dropFirst(stem.count)) }

    func changesExtension(to name: String) -> Bool {
        guard !item.isFolder, !suffix.isEmpty else { return false }
        return (item.name as NSString).pathExtension.caseInsensitiveCompare((name as NSString).pathExtension) != .orderedSame
    }

    struct Key: Hashable {
        let parent: FileIdentity
        let name: String
    }

    func key(for name: String) -> Key {
        let key = caseSensitive ? name : name.folding(options: .caseInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        return Key(parent: parent, name: key)
    }

    func validate(_ name: String) throws {
        try Files.validate(name)
        var original = stat(), directory = stat()
        guard lstat(item.url.path, &original) == 0, FileIdentity(original) == identity,
              stat(folder.path, &directory) == 0, FileIdentity(directory) == parent else {
            throw RenameProblem("“" + item.name + "” or its folder was moved or replaced. Select it again.")
        }
        let destination = folder.appendingPathComponent(name, isDirectory: item.url.hasDirectoryPath)
        var other = stat()
        if lstat(destination.path, &other) == 0 {
            guard key(for: name) == key(for: item.name), FileIdentity(other) == identity else {
                throw RenameProblem("“" + name + "” already exists in this folder.")
            }
        } else if errno != ENOENT {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

enum RenameRule {
    case numbered(base: String, start: Int)
    case replace(find: String, with: String)
    case prefix(String)
    case suffix(String)

    func names(for entries: [RenameSource]) throws -> [String] {
        try entries.enumerated().map { offset, entry in
            let stem: String
            switch self {
            case let .numbered(base, start):
                try Files.validate(base)
                guard start >= 0, start <= Int.max - offset else {
                    throw RenameProblem("Enter a non-negative starting number.")
                }
                stem = base + " (\(start + offset))"
            case let .replace(find, replacement):
                guard !find.isEmpty else { throw RenameProblem("Enter the text to find.") }
                stem = entry.stem.replacingOccurrences(of: find, with: replacement)
            case .prefix(let text): stem = text + entry.stem
            case .suffix(let text): stem = entry.stem + text
            }
            try Files.validate(stem)
            return stem + entry.suffix
        }
    }
}

struct RenameResult {
    let changes: [RestorePoint]
    let outputs: [URL]
    let error: String?
}

/// A plan never overwrites another entry or relies on a rename freeing up
/// a destination in the same batch. This keeps every undo independently safe.
struct RenamePlan {
    let sources: [RenameSource]
    let names: [String]
    let changed: [Int]

    init(sources: [RenameSource], names: [String], cancelled: () -> Bool = { false }) throws {
        let urls = sources.map { $0.item.url }
        guard !sources.isEmpty, sources.count == names.count, Files.topLevel(urls).count == urls.count else {
            throw RenameProblem("Select individual items without their parent folders.")
        }
        var destinations = Set<RenameSource.Key>()
        var changed = [Int]()
        for (index, source) in sources.enumerated() {
            if cancelled() { throw CancellationError() }
            let name = names[index]
            guard destinations.insert(source.key(for: name)).inserted else {
                throw RenameProblem("Multiple items would be named “" + name + "” in the same folder.")
            }
            try source.validate(name)
            if !source.item.name.utf8.elementsEqual(name.utf8) { changed.append(index) }
        }
        guard !changed.isEmpty else { throw RenameProblem("No names would change.") }
        self.sources = sources
        self.names = names
        self.changed = changed
    }

    func apply() -> RenameResult {
        var completed: [(Int, RestorePoint)] = []
        var outputs = sources.map { $0.item.url }
        do {
            for index in changed {
                let source = sources[index]
                try source.validate(names[index])
                let output = try Files.rename(source.item.url, to: names[index])
                outputs[index] = output
                guard let inverse = RestorePoint(source.item.url, output) else {
                    throw RenameProblem("“" + names[index] + "” was renamed but could not be verified for undo.")
                }
                completed.append((index, inverse))
            }
            return RenameResult(changes: completed.map { $0.1 }, outputs: outputs, error: nil)
        } catch {
            // An entry may appear between preview and the final exclusive move.
            // Restore completed changes in reverse order, keeping failed ones undoable.
            var remaining: [RestorePoint] = []
            for (index, inverse) in completed.reversed() {
                do { outputs[index] = try inverse.restore() }
                catch { remaining.append(inverse) }
            }
            let message = remaining.isEmpty ? "" : " \(remaining.count) changes remain in Undo history."
            return RenameResult(changes: remaining.reversed(), outputs: outputs, error: error.localizedDescription + message)
        }
    }
}
