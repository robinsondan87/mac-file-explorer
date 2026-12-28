import Darwin
import Foundation

enum SFTPProblem: Error, LocalizedError, Equatable {
    case address, name, listing, unknownHost, login, connection, denied, unavailable, unsafeFile, collision, changed
    case publish, tooLarge, cancelled, cleanup, local

    var errorDescription: String? {
        switch self {
        case .address: return "Use sftp://user@server:22/folder or an SSH host alias. Leave out passwords, queries and fragments."
        case .name: return "Choose a simple name without control characters, slashes, double quotes or wildcard characters."
        case .listing: return "The server returned an unreadable directory listing. Try a different folder."
        case .unknownHost: return "Host key unverified or changed. Verify the server fingerprint independently and establish trust with OpenSSH in Terminal before connecting."
        case .login: return "Key sign-in failed. Check your SSH username, agent and IdentityFile in ~/.ssh/config. File Explorer does not request passwords."
        case .connection: return "Couldn’t reach this SFTP server. Check the SSH profile, network and port."
        case .denied: return "Access denied. Check folder permissions on the server."
        case .unavailable: return "The remote file or folder is unavailable. Refresh and try again."
        case .unsafeFile: return "Only regular files can be transferred. Folders, links and special files are excluded."
        case .collision: return "A file with this name already exists. Choose another name or destination."
        case .changed: return "The file changed during the transfer. Refresh the folder and try again."
        case .publish: return "Couldn’t publish the upload. Choose an unused name and check that the server supports hard links."
        case .tooLarge: return "The directory listing is too large. Open a smaller subfolder using its full address."
        case .cancelled: return "Operation cancelled. Refresh to check for any transfers that had already finished."
        case .cleanup: return "Couldn’t remove the temporary .explorer-upload folder. Reconnect and check the destination."
        case .local: return "Check the local folder, file permissions and available space."
        }
    }

    /// Never display or persist the raw server greeting, SSH diagnostics, or
    /// command output. They can include local key paths and untrusted text.
    static func classify(_ diagnostic: String, fallback: Self) -> Self {
        let text = diagnostic.lowercased()
        if text.contains("host key") || text.contains("host identification") || text.contains("known_hosts") { return .unknownHost }
        if text.contains("publickey") || text.contains("authentication failed") { return .login }
        if text.contains("permission denied") { return .denied }
        if text.contains("no such file") || text.contains("not found") || text.contains("can't ls") { return .unavailable }
        if text.contains("connection") || text.contains("timed out") || text.contains("could not resolve") { return .connection }
        return fallback
    }
}

struct SFTPAddress: Equatable, Sendable {
    let host: String
    let user: String?
    let port: Int?
    private(set) var path: String?
    var destination: String { (user.map { $0 + "@" } ?? "") + host }
    var string: String {
        var parts = URLComponents()
        parts.scheme = "sftp"
        parts.user = user
        parts.host = host
        parts.port = port
        parts.path = path ?? ""
        return parts.string ?? ""
    }

    init(_ value: String) throws {
        let raw = value.trimmingCharacters(in: .whitespacesAndNewlines)
        let address = raw.lowercased().hasPrefix("sftp://") ? raw : "sftp://" + raw
        // Parse the authority separately. URLComponents can escape an already
        // encoded "%20" a second time when another segment has a literal space.
        let body = address.dropFirst(7)
        let authority = body.prefix(while: { $0 != "/" })
        let encodedPath = String(body.dropFirst(authority.count))
        guard address.utf8.count <= 4096, !Self.containsControl(raw),
              !address.contains("#"), !address.contains("?"),
              let parts = URLComponents(string: "sftp://" + authority),
              let host = parts.host, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.user.map(Self.validToken) ?? true,
              parts.port.map({ (1...65535).contains($0) }) ?? true,
              !encodedPath.lowercased().contains("%2f"),
              let decodedPath = encodedPath.removingPercentEncoding else { throw SFTPProblem.address }
        let expected = (parts.user.map { $0 + "@" } ?? "") + host + (parts.port.map { ":\($0)" } ?? "")
        guard authority == expected, !host.isEmpty else { throw SFTPProblem.address }
        if host.hasPrefix("["), host.hasSuffix("]") {
            var ip = in6_addr()
            guard inet_pton(AF_INET6, String(host.dropFirst().dropLast()), &ip) == 1 else { throw SFTPProblem.address }
        } else if !Self.validToken(host) { throw SFTPProblem.address }
        self.host = host
        user = parts.user
        port = parts.port
        if !decodedPath.isEmpty { path = try Self.path(decodedPath) }
    }

    private static func validToken(_ value: String) -> Bool {
        guard let first = value.utf8.first, first != 45, value != ".", value != "..", value.utf8.count <= 253 else { return false }
        return value.utf8.allSatisfy {
            switch $0 {
            case 48...57, 65...90, 97...122, 45, 46, 95: return true
            default: return false
            }
        }
    }
    private static func containsControl(_ value: String) -> Bool {
        value.unicodeScalars.contains {
            CharacterSet.controlCharacters.contains($0) || CharacterSet.newlines.contains($0)
        }
    }
    static func validName(_ value: String) -> Bool {
        !value.trimmingCharacters(in: .whitespaces).isEmpty && value != "." && value != ".." &&
            !containsControl(value) && value.utf8.count <= 255 &&
            value.rangeOfCharacter(from: CharacterSet(charactersIn: "/\\\"*?[]{}")) == nil
    }

    private static func path(_ value: String) throws -> String {
        let pieces = value.split(separator: "/").map(String.init)
        guard value.hasPrefix("/"), value.utf8.count < 3000, pieces.allSatisfy(validName) else { throw SFTPProblem.name }
        return "/" + pieces.joined(separator: "/")
    }

    func at(_ folder: String) throws -> Self {
        var changed = self
        changed.path = try Self.path(folder)
        return changed
    }

    func child(_ name: String) throws -> Self {
        guard let path, Self.validName(name) else { throw SFTPProblem.name }
        return try at((path == "/" ? "/" : path + "/") + name)
    }

    var parent: Self? {
        guard let path, path != "/" else { return nil }
        return try? at((path as NSString).deletingLastPathComponent)
    }

    // The remote path is sent as a quoted batch command. Passing it as a
    // positional argument can make sftp start an implicit download instead.
    var arguments: [String] {
        let options = ["BatchMode=yes", "StrictHostKeyChecking=yes", "UpdateHostKeys=no", "VerifyHostKeyDNS=no",
                       "PreferredAuthentications=publickey", "UseKeychain=yes",
                       "RequestTTY=no", "ForwardAgent=no", "ClearAllForwardings=yes",
                       "PermitLocalCommand=no", "RemoteCommand=none", "ControlMaster=no",
                       "ControlPath=none", "ConnectTimeout=12", "ServerAliveInterval=10", "ServerAliveCountMax=2"]
        return ["-N", "-oLogLevel=ERROR"] + options.map { "-o" + $0 } + (port.map { ["-P", String($0)] } ?? [])
            + ["-b", "-", "--", destination]
    }

    var changeDirectory: String { path.map { "@cd \"" + $0 + "\"\n" } ?? "" }
}

struct SFTPProfile: Equatable {
    let name: String
    let address: SFTPAddress
    private static let key = "Explorer.SFTP.profiles"

    init(name: String, address: SFTPAddress) throws {
        let label = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !label.isEmpty, label.count <= 100, !label.contains("://"),
              label.rangeOfCharacter(from: .controlCharacters) == nil else { throw SFTPProblem.name }
        self.name = label
        self.address = address
    }
    static func saved(in store: UserDefaults = .standard) -> [Self] {
        let records = store.array(forKey: key) as? [[String: String]] ?? []
        return records.compactMap { record in
            guard let name = record["name"], let value = record["address"] else { return nil }
            return try? Self(name: name, address: SFTPAddress(value))
        }
    }
    func store(_ remember: Bool, in store: UserDefaults = .standard) {
        var all = Self.saved(in: store).filter { $0.name.caseInsensitiveCompare(name) != .orderedSame }
        if remember { all.insert(self, at: 0) }
        store.set(all.map { ["name": $0.name, "address": $0.address.string] }, forKey: Self.key)
    }
}

struct SFTPEntry: Equatable, Sendable {
    enum Kind: String { case folder = "Folder", file = "File", link = "Link", other = "Special" }
    let name: String
    let kind: Kind
    let size: Int64
    let modified: String
    var supported: Bool { (kind == .file || kind == .folder) && SFTPAddress.validName(name) }
}

struct SFTPListing: Sendable {
    let location: SFTPAddress
    let entries: [SFTPEntry]

    /// Parse numeric, long, unadorned listings. Consume exactly one separator
    /// after the timestamp so spaces in the actual filename survive.
    init(_ output: Data, address: SFTPAddress) throws {
        guard let text = String(data: output, encoding: .utf8) else { throw SFTPProblem.listing }
        var lines = text.components(separatedBy: "\n")
        let prefix = "Remote working directory: "
        guard let header = lines.first, header.hasPrefix(prefix) else { throw SFTPProblem.listing }
        location = try address.at(String(header.dropFirst(prefix.count)))
        lines.removeFirst()
        let pattern = try NSRegularExpression(pattern: #"^([bcdlps-])[rwxstST-]{9}[+.@]?[ ]+\S+[ ]+\S+[ ]+\S+[ ]+([0-9]+)[ ]+(\S+[ ]+\d{1,2}[ ]+(?:\d{4}|\d{1,2}:\d\d)) (.+)$"#)
        var found = [SFTPEntry]()
        for line in lines where !line.isEmpty {
            let raw = line as NSString
            guard let match = pattern.firstMatch(in: line, range: NSRange(location: 0, length: raw.length)),
                  let size = Int64(raw.substring(with: match.range(at: 2))) else { throw SFTPProblem.listing }
            let name = raw.substring(with: match.range(at: 4))
            if name == "." || name == ".." { continue }
            let kind: SFTPEntry.Kind
            switch line.first {
            case "d": kind = .folder
            case "-": kind = .file
            case "l": kind = .link
            default: kind = .other
            }
            found.append(SFTPEntry(name: name, kind: kind, size: size, modified: raw.substring(with: match.range(at: 3))))
        }
        entries = found.sorted {
            if ($0.kind == .folder) != ($1.kind == .folder) { return $0.kind == .folder }
            return $0.name.localizedStandardCompare($1.name) == .orderedAscending
        }
    }
}
