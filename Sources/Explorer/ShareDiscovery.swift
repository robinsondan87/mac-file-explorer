import AppKit

/// Enumerate SMB disk shares using the system client. Authentication for an
/// actual mount always goes through NetFS. Never pass credentials on argv.
enum ShareDiscovery {
    static func server(_ raw: String) -> URL? {
        var text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("\\\\") || text.hasPrefix("//") {
            text = "smb:" + text.replacingOccurrences(of: "\\", with: "/")
        }
        guard let parts = URLComponents(string: text), parts.scheme?.lowercased() == "smb",
              parts.user == nil, parts.password == nil, parts.fragment == nil, parts.query == nil,
              parts.path == "" || parts.path == "/", let host = parts.host, !host.isEmpty,
              !host.hasPrefix("-"), host.allSatisfy({ $0.isLetter || $0.isNumber || ".-_:[]".contains($0) }),
              parts.port.map({ (1...65535).contains($0) }) ?? true else { return nil }
        return parts.url
    }

    static func parse(_ output: String) -> [String] {
        var names = Set<String>()
        for row in output.components(separatedBy: .newlines) {
            guard let match = row.range(of: #"\s{2,}Disk(?:\s|$)"#, options: .regularExpression) else { continue }
            let name = row[..<match.lowerBound].trimmingCharacters(in: .whitespaces)
            guard !name.isEmpty, name != ".", name != "..", !name.contains("/"), !name.contains("\\"),
                  !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { continue }
            names.insert(name)
        }
        return names.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    static func list(_ server: URL, guest: Bool) throws -> [String] {
        guard Self.server(server.absoluteString) != nil, let host = server.host else { throw URLError(.badURL) }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/smbutil")
        process.arguments = ["view", "-N"] + (guest ? ["-g"] : []) + ["//" + host + (server.port.map { ":\($0)" } ?? "")]
        process.environment = ["LC_ALL": "C", "PATH": "/usr/bin:/bin"]
        let output = Pipe()
        process.standardOutput = output
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try process.run()
        DispatchQueue.global().asyncAfter(deadline: .now() + 12) {
            if process.isRunning { process.terminate() }
        }
        let bytes = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else { throw URLError(.cannotConnectToHost) }
        return parse(String(decoding: bytes, as: UTF8.self))
    }
}

extension ExplorerController {
    func browseShares(_ server: URL, guest: Bool, remember: Bool, inNewTab: Bool) {
        guard let window else { return }
        let progress = NSAlert()
        progress.messageText = "Looking for shared folders on " + (server.host ?? "server")
        progress.addButton(withTitle: "Cancel")
        progress.beginSheetModal(for: window)
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            let result = try? ShareDiscovery.list(server, guest: guest)
            DispatchQueue.main.async { [weak self] in
                guard let self, progress.window.sheetParent === window else { return }
                window.endSheet(progress.window)
                guard let shares = result, !shares.isEmpty else {
                    alert("No available shares found", "Check the server address and guest access. If a sign-in is required, connect to a full path such as smb://nas/Photos.")
                    return
                }
                let prompt = NSAlert()
                prompt.messageText = "Choose a shared folder"
                prompt.informativeText = server.host ?? ""
                let choice = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 320, height: 26))
                choice.addItems(withTitles: shares)
                prompt.accessoryView = choice
                prompt.addButton(withTitle: "Connect")
                prompt.addButton(withTitle: "Cancel")
                guard prompt.runModal() == .alertFirstButtonReturn, let name = choice.titleOfSelectedItem,
                      let share = NetworkShare(server.appendingPathComponent(name, isDirectory: true).absoluteString,
                                               guest: guest) else { return }
                if remember { share.remember(true) }
                connect(share, inNewTab: inNewTab)
            }
        }
    }
}
