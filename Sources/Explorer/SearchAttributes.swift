import Foundation
import UniformTypeIdentifiers

/// Metadata constraints are checked on the current file, even for Spotlight
/// matches. This keeps indexed folders, offline shares and archives consistent.
struct SearchAttributes {
    private enum Comparison: String, CaseIterable {
        case atLeast = ">=", atMost = "<=", after = ">", before = "<", equal = "="
        init(consuming text: inout String) {
            self = Self.allCases.first { text.hasPrefix($0.rawValue) } ?? .equal
            if text.hasPrefix(rawValue) { text.removeFirst(rawValue.count) }
        }

        func includes<T: Comparable>(_ value: T, from lower: T, until upper: T? = nil) -> Bool {
            switch self {
            case .before: return value < lower
            case .atMost: return upper.map { value < $0 } ?? (value <= lower)
            case .after: return upper.map { value >= $0 } ?? (value > lower)
            case .atLeast: return value >= lower
            case .equal: return upper.map { value >= lower && value < $0 } ?? (value == lower)
            }
        }
    }

    private var sizes: [(Comparison, Int64)] = []
    private var modified: [(Comparison, DateInterval)] = []
    private var extensions: [String] = []
    private var kinds: [FileKindFilter] = []
    private var tags: [String] = []
    private(set) var text: String
    var constrained: Bool { !sizes.isEmpty || !modified.isEmpty || !extensions.isEmpty || !kinds.isEmpty || !tags.isEmpty }

    init?(_ input: String, now: Date = Date(), calendar: Calendar = .current) {
        var tokens = [String](), word = "", quoted = false
        for ch in input {
            if ch == "\"" { quoted.toggle() }
            if ch.isWhitespace && !quoted {
                if !word.isEmpty { tokens.append(word); word = "" }
            } else { word.append(ch) }
        }
        if !word.isEmpty { tokens.append(word) }
        var remainder: [String] = []
        var i = 0
        while i < tokens.count {
            let token = tokens[i]
            i += 1
            let parts = token.lowercased().split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false)
            guard parts.count == 2, ["size", "datemodified", "modified", "ext", "kind", "tag"].contains(parts[0]) else {
                remainder.append(token)
                continue
            }
            var raw = String(parts[1])
            if raw.isEmpty, i < tokens.count { raw = tokens[i].lowercased(); i += 1 }
            raw = raw.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            if parts[0] == "kind" {
                guard let kind = FileKindFilter(raw) else { return nil }
                kinds.append(kind)
                continue
            }
            if parts[0] == "tag" {
                guard !raw.isEmpty else { return nil }
                tags.append(raw)
                continue
            }
            if parts[0] == "ext" {
                if raw.hasPrefix("*.") { raw.removeFirst() }
                if raw.hasPrefix(".") { raw.removeFirst() }
                guard !raw.isEmpty else { return nil }
                extensions.append("." + raw)
                continue
            }
            let comparison = Comparison(consuming: &raw)
            if raw.isEmpty, i < tokens.count { raw = tokens[i].lowercased(); i += 1 }
            if parts[0] == "size" {
                if raw.last?.isNumber == true, i < tokens.count, Self.units[tokens[i].lowercased()] != nil {
                    raw += tokens[i].lowercased(); i += 1
                }
                let magnitude = raw.prefix { $0.isNumber || $0 == "." }
                guard let value = Double(magnitude), let scale = Self.units[String(raw.dropFirst(magnitude.count))],
                      value.isFinite, value >= 0, value * scale < Double(Int64.max) else { return nil }
                sizes.append((comparison, Int64(value * scale)))
            } else {
                if (raw == "this" || raw == "last"), i < tokens.count {
                    raw += " " + tokens[i].lowercased()
                    i += 1
                }
                guard let interval = Self.interval(raw, now: now, calendar: calendar) else { return nil }
                modified.append((comparison, interval))
            }
        }
        text = remainder.joined(separator: " ")
        if text.isEmpty && constrained { text = "*" }
    }

    private static let units: [String: Double] = [
        "": 1, "b": 1, "kb": 1024, "mb": 1_048_576, "gb": 1_073_741_824, "tb": 1_099_511_627_776,
        "kib": 1024, "mib": 1_048_576, "gib": 1_073_741_824, "tib": 1_099_511_627_776
    ]

    private static func interval(_ raw: String, now: Date, calendar: Calendar) -> DateInterval? {
        let unit: Calendar.Component
        switch raw {
        case "today", "yesterday": unit = .day
        case "this week", "last week": unit = .weekOfYear
        case "this month", "last month": unit = .month
        case "this year", "last year": unit = .year
        default:
            let parts = raw.split(separator: "-", omittingEmptySubsequences: false)
            guard parts.count == 3, parts[0].count == 4, let year = Int(parts[0]),
                  let month = Int(parts[1]), let day = Int(parts[2]) else { return nil }
            var gregorian = Calendar(identifier: .gregorian)
            gregorian.timeZone = calendar.timeZone
            let components = DateComponents(year: year, month: month, day: day)
            guard components.isValidDate(in: gregorian), let date = gregorian.date(from: components) else { return nil }
            return gregorian.dateInterval(of: .day, for: date)
        }
        guard let present = calendar.dateInterval(of: unit, for: now) else { return nil }
        if raw == "yesterday" || raw.hasPrefix("last ") {
            return calendar.dateInterval(of: unit, for: present.start.addingTimeInterval(-1))
        }
        return present
    }

    func indexPredicate(matching name: NSPredicate, allNames: Bool) -> NSPredicate {
        var predicates: [NSPredicate] = allNames && constrained ? [] : [name]
        if !tags.isEmpty {
            let alternatives = tags.map { NSPredicate(format: "%K ==[cd] %@", "kMDItemUserTags", $0) }
            predicates.append(alternatives.count == 1 ? alternatives[0] : NSCompoundPredicate(orPredicateWithSubpredicates: alternatives))
        }
        if !kinds.isEmpty, kinds.allSatisfy({ !$0.indexTypes.isEmpty }) {
            let alternatives = kinds.flatMap(\.indexTypes).map {
                NSPredicate(format: "%K == %@", NSMetadataItemContentTypeTreeKey, $0)
            }
            predicates.append(alternatives.count == 1 ? alternatives[0] : NSCompoundPredicate(orPredicateWithSubpredicates: alternatives))
        }
        if !extensions.isEmpty {
            // NSMetadataQuery throws for a one-child compound predicate.
            let alternatives = extensions.map {
                NSPredicate(format: "%K ENDSWITH[cd] %@", NSMetadataItemFSNameKey, $0)
            }
            predicates.append(alternatives.count == 1 ? alternatives[0] : NSCompoundPredicate(orPredicateWithSubpredicates: alternatives))
        }
        for (test, size) in sizes {
            let op = test == .equal ? "==" : test.rawValue
            predicates.append(NSPredicate(format: "%K " + op + " %@", NSMetadataItemFSSizeKey, NSNumber(value: size)))
        }
        for (test, period) in modified {
            let key = NSMetadataItemFSContentChangeDateKey
            if test == .equal || test == .atLeast || test == .after {
                predicates.append(NSPredicate(format: "%K >= %@", key, (test == .after ? period.end : period.start) as NSDate))
            }
            if test == .equal || test == .before || test == .atMost {
                predicates.append(NSPredicate(format: "%K < %@", key, (test == .before ? period.start : period.end) as NSDate))
            }
        }
        if predicates.isEmpty { return name }
        return predicates.count == 1 ? predicates[0] : NSCompoundPredicate(andPredicateWithSubpredicates: predicates)
    }

    func matches(_ item: FileItem) -> Bool {
        if !extensions.isEmpty, !extensions.contains(where: { item.name.lowercased().hasSuffix($0) }) { return false }
        for (test, count) in sizes {
            guard !item.isFolder, let bytes = item.size, test.includes(bytes, from: count) else { return false }
        }
        for (test, interval) in modified {
            guard let date = item.modified, test.includes(date, from: interval.start, until: interval.end) else { return false }
        }
        if !kinds.isEmpty, !kinds.contains(where: { $0.matches(item) }) { return false }
        if !tags.isEmpty {
            guard item.url.isFileURL, !item.isLink,
                  let labels = try? item.url.resourceValues(forKeys: [.tagNamesKey]).tagNames,
                  labels.contains(where: { label in
                      tags.contains { label.compare($0, options: [.caseInsensitive, .diacriticInsensitive]) == .orderedSame }
                  }) else { return false }
        }
        return true
    }
}

/// Kind is intentionally independent of the localised labels in the Type
/// column. Use the same file categories in Spotlight, archives and on disk.
private enum FileKindFilter {
    case file, folder, document, archive, application, type(UTType)

    init?(_ value: String) {
        switch value {
        case "file", "files": self = .file
        case "folder", "folders", "directory": self = .folder
        case "document", "documents", "doc": self = .document
        case "text": self = .type(.text)
        case "pdf": self = .type(.pdf)
        case "code": self = .type(.sourceCode)
        case "spreadsheet": self = .type(.spreadsheet)
        case "presentation": self = .type(.presentation)
        case "picture", "pictures", "image", "images", "photo", "photos": self = .type(.image)
        case "audio", "song", "music": self = .type(.audio)
        case "video", "movie", "movies": self = .type(.movie)
        case "zip", "archive", "archives", "compressed": self = .archive
        case "application", "app", "program": self = .application
        default: return nil
        }
    }

    var indexTypes: [String] {
        switch self {
        case .folder: return [UTType.folder.identifier]
        case .application: return [UTType.application.identifier]
        case .type(let type): return [type.identifier]
        // There is no single reliable Spotlight category for all documents
        // or compressed formats. Validate the broad match against the name.
        default: return []
        }
    }

    func matches(_ item: FileItem) -> Bool {
        if case .folder = self { return item.isFolder }
        guard !item.isFolder else { return false }
        let ext = item.url.pathExtension.lowercased()
        let type = UTType(filenameExtension: ext) ?? .data
        switch self {
        case .file: return true
        case .folder: return false
        case .type(let requested): return type.conforms(to: requested)
        case .application: return ext == "app" || type.conforms(to: .application)
        case .archive: return type.conforms(to: .archive) || ["zip", "rar", "7z", "tar", "gz", "bz2", "xz"].contains(ext)
        case .document:
            return type.conforms(to: .text) || type.conforms(to: .pdf)
                || type.conforms(to: .spreadsheet) || type.conforms(to: .presentation)
                || ["doc", "docx", "docm", "odt", "pages", "rtfd", "xls", "xlsx", "ppt", "pptx", "numbers", "key"].contains(ext)
        }
    }
}
