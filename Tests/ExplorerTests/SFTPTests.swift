import AppKit
import XCTest
@testable import Explorer

final class SFTPTests: XCTestCase {
    func testAddressesPreserveSpacesSSHConfigAliasesAndPorts() throws {
        let alias = try SFTPAddress("work-ssh")
        XCTAssertNil(alias.path)
        XCTAssertEqual(alias.destination, "work-ssh")
        XCTAssertEqual(alias.string, "sftp://work-ssh")
        XCTAssertNil(try alias.at("/").parent)
        let typed = try SFTPAddress("sftp://user.name@files.example.org:2222/Folder A/Dev%20files/")
        XCTAssertEqual(typed.user, "user.name")
        XCTAssertEqual(typed.port, 2222)
        XCTAssertEqual(typed.path, "/Folder A/Dev files")
        XCTAssertEqual(typed.destination, "user.name@files.example.org")
        XCTAssertEqual(try SFTPAddress(typed.string), typed)
        XCTAssertEqual(try typed.parent?.child("Dev files"), typed)
        XCTAssertEqual(typed.changeDirectory, "@cd \"/Folder A/Dev files\"\n")
        let v6 = try SFTPAddress("sftp://user@[2001:db8::1]:2022/Reports")
        XCTAssertEqual(v6.destination, "user@[2001:db8::1]")
        XCTAssertEqual(try SFTPAddress(v6.string), v6)
    }

    func testRejectPasswordsOptionsControlsAndBatchInjection() throws {
        for bad in [
            "", "sftp://", "user:secret@host", "sftp://user:@host", "sftp://user%3Asecret@host",
            "sftp://server/folder?p=secret", "sftp://server/a#fragment", "sftp://server:0/",
            "sftp://server:65536", "sftp://-option", "-Fconfig", "-option@server", "sftp://user@-option",
            "sftp://bad name", "sftp://host;echo", "sftp://server/Foo%0A!echo", "sftp://server/Foo\n!echo",
            "sftp://server/a%2fb", "sftp://server/%2E%2E", "sftp://server/%00", "sftp://server/%22",
            "sftp://server/tmp*", "sftp://server/foo[0]", "sftp://server/foo%5C", "https://server/"
        ] {
            XCTAssertThrowsError(try SFTPAddress(bad), bad)
        }
        for name in ["", ".", "..", "a/b", "a\n!b", "test\r", "*.txt", "foo?", "\"", "[list]", "{a,b}", "\\"] {
            XCTAssertFalse(SFTPAddress.validName(name), name)
        }
        XCTAssertTrue(SFTPAddress.validName("My team's budget 2026.pdf"))
        XCTAssertTrue(SFTPAddress.validName("-preserve.txt"))
    }

    func testSSHArgumentsAreSeparateFromRemotePathsAndUseExistingTrust() throws {
        let target = try SFTPAddress("sftp://alice@files.example.org:3022/Website files")
        let args = target.arguments
        XCTAssertTrue(args.contains("-oStrictHostKeyChecking=yes"))
        XCTAssertTrue(args.contains("-oBatchMode=yes"))
        XCTAssertTrue(args.contains("-oPreferredAuthentications=publickey"))
        XCTAssertTrue(args.contains("-oPermitLocalCommand=no"))
        XCTAssertTrue(args.contains("-oUpdateHostKeys=no"))
        XCTAssertTrue(args.contains("-oVerifyHostKeyDNS=no"))
        XCTAssertTrue(args.contains("-oForwardAgent=no"))
        XCTAssertTrue(args.contains("-oControlPath=none"))
        XCTAssertEqual(Array(args.suffix(6)), ["-P", "3022", "-b", "-", "--", "alice@files.example.org"])
        XCTAssertFalse(args.contains { $0.contains("Website") })
    }

    func testProfileSaveUpdateAndForgetWithoutCredentials() throws {
        let domain = "Explorer.Tests.SFTP.\(UUID().uuidString)"
        let defaults = try XCTUnwrap(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let first = try SFTPProfile(name: "Reports", address: SFTPAddress("work/Monthly reports"))
        first.store(true, in: defaults)
        XCTAssertEqual(SFTPProfile.saved(in: defaults), [first])
        let updated = try SFTPProfile(name: "Reports", address: SFTPAddress("work/Annual reports"))
        updated.store(true, in: defaults)
        XCTAssertEqual(SFTPProfile.saved(in: defaults), [updated])
        let records = try XCTUnwrap(defaults.array(forKey: "Explorer.SFTP.profiles") as? [[String: String]])
        XCTAssertEqual(Set(try XCTUnwrap(records.first).keys), ["name", "address"])
        updated.store(false, in: defaults)
        XCTAssertTrue(SFTPProfile.saved(in: defaults).isEmpty)
        defaults.set([["name":"Bad", "address":"sftp://user:secret@example.org"]], forKey: "Explorer.SFTP.profiles")
        XCTAssertTrue(SFTPProfile.saved(in: defaults).isEmpty)
    }

    func testLongListingKeepsSpacesAndDisablesLinksAndGlobs() throws {
        let data = Data("""
        Remote working directory: /My files
        drwxrwxr-x    ? 1000     42            31 Dec 28 06:56 .
        drwxrwxrwx    ? alice    users        188 Dec 28 06:56 ..
        -rw-r--r--    1 1000     42            17 Dec 28 06:56  My  sample é .txt
        drwx------    2 1000     42            55 Jan  7  2023 Photos
        lrwxrwxrwx    1 2000     42             6 Feb  8 11:00 Other
        -rw-r--r--    1 1000     42            33 Mar  9 12:00 Copy[1].txt
        """.utf8)
        let listing = try SFTPListing(data, address: SFTPAddress("files"))
        XCTAssertEqual(listing.location.path, "/My files")
        XCTAssertEqual(listing.entries.count, 4)
        XCTAssertEqual(listing.entries.first?.kind, .folder)
        XCTAssertEqual(listing.entries.first?.name, "Photos")
        let sample = try XCTUnwrap(listing.entries.first(where: { $0.name.contains("sample") }))
        XCTAssertEqual(sample.name, " My  sample é .txt")
        XCTAssertEqual(sample.size, 17)
        XCTAssertTrue(sample.supported)
        XCTAssertEqual(listing.entries.filter { !$0.supported }.count, 2)
        XCTAssertThrowsError(try SFTPListing(Data("Remote working directory: /\nunknown format".utf8), address: SFTPAddress("files")))
    }

    func testCancellationAndUnsafeItemsStopBeforeLogin() throws {
        let target = try SFTPAddress("sftp://files.example.org/test")
        let client = SFTPClient()
        client.cancel()
        XCTAssertThrowsError(try client.list(target)) { XCTAssertEqual($0 as? SFTPProblem, .cancelled) }
        let link = SFTPEntry(name: "a", kind: .link, size: 3, modified: "")
        let folder = FileManager.default.temporaryDirectory
        XCTAssertThrowsError(try client.download(link, at: target, into: folder)) { XCTAssertEqual($0 as? SFTPProblem, .unsafeFile) }
        XCTAssertThrowsError(try client.upload(folder, named: "a\n!b", to: target)) { XCTAssertEqual($0 as? SFTPProblem, .name) }
        XCTAssertEqual(SFTPProblem.classify("Host key verification failed", fallback: .connection), .unknownHost)
        XCTAssertEqual(SFTPProblem.classify("Permission denied (publickey).", fallback: .connection), .login)
        XCTAssertFalse(SFTPProblem.classify("server greeting", fallback: .listing).localizedDescription.contains("server greeting"))
    }

    @MainActor func testBrowserHasAddressAndInactiveTransfersBeforeConnecting() throws {
        _ = NSApplication.shared
        let browser = SFTPBrowser()
        let window = try XCTUnwrap(browser.window)
        defer { window.close() }
        let view = try XCTUnwrap(window.contentView)
        view.layoutSubtreeIfNeeded()
        let buttons = view.subviews.compactMap { $0 as? NSButton }
        for title in ["Upload…", "Download…"] {
            let button = try XCTUnwrap(buttons.first { $0.title == title })
            XCTAssertFalse(button.isEnabled)
            XCTAssertGreaterThan(button.frame.width, 55)
            XCTAssertTrue(view.bounds.contains(button.frame))
        }
        let address = try XCTUnwrap(view.subviews.flatMap(\.subviews).compactMap { $0 as? NameField }.first)
        XCTAssertGreaterThan(address.bounds.width, 250)
        XCTAssertTrue(address.isEnabled)
        XCTAssertNil(address.action, "Leaving the address field must never start a connection")
        let connect = try XCTUnwrap(view.subviews.flatMap(\.subviews).compactMap { $0 as? NSButton }
            .first { $0.title == "Connect" })
        XCTAssertFalse(connect.isEnabled)
        window.makeFirstResponder(address)
        address.selectText(nil)
        window.makeFirstResponder(nil)
        XCTAssertNil(window.attachedSheet)
        address.stringValue = "sftp://files.example.org/Example"
        browser.controlTextDidChange(Notification(name: NSControl.textDidChangeNotification, object: address))
        XCTAssertTrue(connect.isEnabled)
        XCTAssertTrue(address.isEnabled)
        XCTAssertNil(window.attachedSheet)
    }
}
