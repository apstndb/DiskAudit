import XCTest
import Darwin
@testable import AuditCore

final class AuditTests: XCTestCase {
    private let fm = FileManager.default
    private var home: URL!

    override func setUpWithError() throws {
        // Foundation can shorten /private/var to /var even after resolving
        // symlinks. The production home opener correctly rejects that alias.
        let scratch = URL(fileURLWithPath: fm.currentDirectoryPath).appendingPathComponent(".tmp")
        try fm.createDirectory(at: scratch, withIntermediateDirectories: true)
        home = scratch.appendingPathComponent("disk-audit-" + UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
    }

    override func tearDownWithError() throws {
        if let home { try fm.removeItem(at: home) }
    }

    @discardableResult
    func file(_ path: String) throws -> URL {
        let url = home.appendingPathComponent(path)
        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(repeating: 37, count: 32768).write(to: url)
        return url
    }

    func testProtectedBreakdownAndPrivacy() throws {
        let profile = try Profile(data: Data("""
        {"version":1,"containers":{"org.example.Editor":"Sample Editor"},
         "excludeNames":["private"],"excludePrefixes":["scratch-"],
         "excludeSuffixes":[".archive"],"excludeFragments":["ignored-part"]}
        """.utf8))
        let base = "Library/Containers/org.example.Editor/Data/"
        let f = try file(base + "Documents/never-publish-me")
        let old = Date(timeIntervalSinceNow: -40 * 86400)
        try fm.setAttributes([.modificationDate: old], ofItemAtPath: f.path)
        try file(base + "Library/Caches/secret")
        try file(base + "Library/personal/file")
        try file("Library/Containers/not-on-list/Data/draft")
        for name in ["Private", "scratch-draft", "backup.ARCHIVE", "an-ignored-part-here"] {
            try file("Library/Containers/\(name)/ignore")
        }
        try fm.createSymbolicLink(at: home.appendingPathComponent(base + "link"), withDestinationURL: home)
        let output = try Audit.run(.protected, in: home.path, profile: profile)
        let rows = output.report.rows
        let containers = try XCTUnwrap(rows.first { $0.id == "containers" })
        XCTAssertEqual(containers.coverage, .complete)
        XCTAssertEqual(containers.allocated, 4 * 32768)
        XCTAssertEqual(containers.older30Days, 32768)
        XCTAssertEqual(containers.counts.excluded, 4)
        XCTAssertEqual(containers.counts.linksSkipped, 1)
        XCTAssertEqual(rows.first { $0.label == "Sample Editor" }?.allocated, 3 * 32768)
        XCTAssertEqual(rows.first { $0.label == "Caches" }?.allocated, 32768)
        XCTAssertEqual(rows.first { $0.id == "trash" }?.coverage, .missing)
        let json = try String(contentsOf: output.url, encoding: .utf8)
        for name in ["never-publish-me", "not-on-list", "secret", "personal", home.path] {
            XCTAssertFalse(json.contains(name))
        }
        XCTAssertEqual(try fm.attributesOfItem(atPath: output.url.path)[.posixPermissions] as? Int, 0o600)
        XCTAssertEqual(try fm.attributesOfItem(atPath: output.url.deletingLastPathComponent().path)[.posixPermissions] as? Int, 0o700)
        XCTAssertFalse(try fm.contentsOfDirectory(atPath: output.url.deletingLastPathComponent().path)
            .contains { $0.hasSuffix(".part") })
    }

    func testPublicDefaultsAndIsolatedProfile() throws {
        try file("Library/Containers/org.example.Editor/Data/Library/private-name/file")
        let plain = try Audit.run(.protected, in: home.path)
        XCTAssertTrue(plain.url.path.hasPrefix(home.path + "/DiskAudit/reports/"))
        XCTAssertFalse(try String(contentsOf: plain.url, encoding: .utf8).contains("org.example.Editor"))
        XCTAssertTrue(Profile.standard.containers.isEmpty)
        let profile = try Profile(data: Data("""
        {"version":1,"reportGroup":"test_group","labels":{"private-name":"Local data"}}
        """.utf8))
        let custom = try Audit.run(.library, in: home.path, profile: profile)
        XCTAssertTrue(custom.url.path.hasPrefix(home.path + "/tmp/test_group/disk-audit/reports/"))
        let store = try Storage(path: home.path, profile: profile)
        defer { withExtendedLifetime(store) {} }
        var scanner = try Scanner(home: store.home, now: Date(),
                                  policy: DetailPolicy(threshold: 1, profile: profile))
        let rows = try scanner.scan(Scope.library.targets[0])
        XCTAssertTrue(rows.contains { $0.label == "Local data" })
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self).contains("private-name"))
    }

    func testProfileCannotExtendScopeOrInjectPaths() throws {
        for input in [
            #"{"version":2}"#, #"{"version":1,"scanRoots":["."]}"#,
            #"{"version":1,"reportGroup":".."}"#, #"{"version":1,"reportGroup":"x/y"}"#,
            #"{"version":1,"containers":{"../../etc":"bad"}}"#,
            #"{"version":1,"labels":{"x":"a\nb"}}"#, #"{"version":1,"excludeFragments":[""]}"#
        ] {
            XCTAssertThrowsError(try Profile(data: Data(input.utf8)))
        }
    }

    func testDeltasAndHardlinks() throws {
        let f = try file("Pictures/a")
        let first = try Audit.run(.protected, in: home.path)
        let row = try XCTUnwrap(first.report.rows.first { $0.id == "pictures" })
        XCTAssertNil(row.change)
        XCTAssertEqual(row.allocated, 32768)
        XCTAssertNotNil(row.unshared)
        try fm.linkItem(at: f, to: home.appendingPathComponent("Pictures/b"))
        try file("Pictures/c")
        let other = try Audit.run(.caches, in: home.path)
        XCTAssertNil(other.report.previous)
        XCTAssertEqual(other.report.rows.count, 23)
        XCTAssertTrue(other.report.rows.allSatisfy { $0.coverage == .missing && $0.allocated == nil })
        let second = try Audit.run(.protected, in: home.path)
        let picture = try XCTUnwrap(second.report.rows.first { $0.id == "pictures" })
        XCTAssertEqual(picture.change, 32768)
        XCTAssertEqual(picture.allocated, 65536)
        XCTAssertEqual(picture.counts.hardLinks, 1)
        XCTAssertNotEqual(first.url, second.url)
    }

    func testCloneAndLibrary() throws {
        let a = try file("Library/Caches/a")
        let b = home.appendingPathComponent("Library/Caches/b")
        try XCTSkipUnless(clonefile(a.path, b.path, 0) == 0, "clonefile unavailable")
        let report = try Audit.run(.library, in: home.path).report
        let row = try XCTUnwrap(report.rows.first)
        XCTAssertEqual(row.allocated, 65536)
        XCTAssertEqual(row.unshared, 0)
        XCTAssertEqual(report.rows.last?.allocated, row.allocated)
    }

    func testSymlinksAndUnsafeDestinations() throws {
        let outside = try file("private/hidden").deletingLastPathComponent()
        try fm.createSymbolicLink(at: home.appendingPathComponent("Library"), withDestinationURL: outside)
        let row = try XCTUnwrap(Audit.run(.library, in: home.path).report.rows.first)
        XCTAssertEqual(row.coverage, .unavailable)
        XCTAssertNil(row.allocated)
        let reports = home.appendingPathComponent("DiskAudit/reports")
        try fm.removeItem(at: reports)
        try fm.createSymbolicLink(at: reports, withDestinationURL: outside)
        XCTAssertThrowsError(try Audit.run(.library, in: home.path))
        XCTAssertEqual(try fm.contentsOfDirectory(atPath: outside.path), ["hidden"])
    }

    func testInaccessibleChildAndUntrustedHistory() throws {
        let path = try file("Pictures/blocked/file").deletingLastPathComponent()
        try file("Pictures/visible")
        try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: path.path)
        defer { _ = chmod(path.path, 0o700) }
        let first = try Audit.run(.protected, in: home.path)
        let row = try XCTUnwrap(first.report.rows.first { $0.id == "pictures" })
        XCTAssertEqual(row.coverage, .partial)
        XCTAssertEqual(row.counts.denied, 1)
        XCTAssertEqual(chmod(path.path, 0o700), 0)
        let second = try Audit.run(.protected, in: home.path)
        XCTAssertNil(second.report.rows.first { $0.id == "pictures" }?.change)
        let link = first.url.deletingLastPathComponent().appendingPathComponent("protected-zzz.json")
        try fm.createSymbolicLink(at: link, withDestinationURL: second.url)
        XCTAssertNil(try Audit.run(.protected, in: home.path).report.previous)
    }

    func testConcurrentAndCanceledScansCannotPublish() async throws {
        let path = home.path
        try withExtendedLifetime(Storage(path: path)) {
            XCTAssertThrowsError(try Audit.run(.caches, in: path)) { error in
                guard case AuditError.busy = error else { return XCTFail("Expected a busy report lock") }
            }
        }
        let job = Task.detached {
            try Audit.run(.caches, in: path) { _ in
                withUnsafeCurrentTask { $0?.cancel() }
            }
        }
        do {
            _ = try await job.value
            XCTFail("Expected cancellation")
        } catch is CancellationError {}
        let directory = home.appendingPathComponent("DiskAudit/reports")
        XCTAssertTrue(try fm.contentsOfDirectory(atPath: directory.path).isEmpty)
    }

    func testAutomaticScanPlansAreClosed() {
        XCTAssertEqual(LaunchPlan(arguments: []), .interactive)
        XCTAssertEqual(LaunchPlan.defaults, [.protected, .library, .caches])
        XCTAssertEqual(LaunchPlan(arguments: ["--scan", "all"]), .once(LaunchPlan.defaults))
        for scope in Scope.allCases {
            XCTAssertEqual(LaunchPlan(arguments: ["--scan", scope.rawValue]), .once([scope]))
        }
        for arguments in [["--scan"], ["--scan", "/"], ["--scan", "../Library"], ["--scan", "all", "/tmp"],
                          ["--output", "here"], ["--scan", "all; exit"]] {
            XCTAssertEqual(LaunchPlan(arguments: arguments), .invalid)
        }
    }

    private func detailRows(threshold: Int64 = 1) throws -> [Row] {
        let store = try Storage(path: home.path)
        defer { withExtendedLifetime(store) {} }
        var scanner = try Scanner(home: store.home, now: Date(), policy: DetailPolicy(threshold: threshold))
        return try scanner.scan(Scope.library.targets[0])
    }

    func testTopTwentyRemainderAgeBandsAndStableMaskedIDs() throws {
        for i in 0..<24 {
            let url = try file("Library/Caches/customer-\(i)/invisible.txt")
            let age = Date(timeIntervalSinceNow: -Double([1, 8, 32, 92, 185, 200][i % 6] * 86400))
            try fm.setAttributes([.modificationDate: age], ofItemAtPath: url.path)
        }
        try file("Library/Caches/customer-23/large")
        try file("Library/Caches/root-file")
        let rows = try detailRows()
        let cache = try XCTUnwrap(rows.first { $0.id == "library/Caches" })
        let items = rows.filter { $0.parent == cache.id }
        XCTAssertEqual(items.filter { $0.label.hasPrefix("Folder ") }.count, 20)
        XCTAssertEqual(items.first?.allocated, 65536)
        XCTAssertEqual(items.first { $0.id.hasSuffix("/remainder") }?.allocated, 4 * 32768)
        XCTAssertEqual(items.first { $0.id.hasSuffix("/direct") }?.allocated, 32768)
        XCTAssertEqual(items.compactMap(\.allocated).reduce(0,+), cache.allocated)
        XCTAssertEqual(cache.allocated, 26 * 32768)
        XCTAssertEqual(cache.older7Days, 20 * 32768)
        XCTAssertEqual(cache.older30Days, 16 * 32768)
        XCTAssertEqual(cache.older90Days, 12 * 32768)
        XCTAssertEqual(cache.older180Days, 8 * 32768)
        XCTAssertEqual(rows.map(\.id), try detailRows().map(\.id))
        XCTAssertFalse(String(decoding: try JSONEncoder().encode(rows), as: UTF8.self).contains("customer"))
        XCTAssertEqual(try detailRows(threshold: 26 * 32768).count, rows.count)
        XCTAssertEqual(try detailRows(threshold: 26 * 32768 + 1).count, 2)
    }

    func testDepthAndSensitiveScopes() throws {
        try file("Library/Developer/Xcode/DerivedData/a/b/c/d/e/f/g/content")
        try file("Library/Mail/private/secret")
        try file("Library/CloudStorage/provider/private")
        let rows = try detailRows()
        XCTAssertEqual(rows.filter { $0.id.hasPrefix("library/Developer/") }.count, 5)
        XCTAssertTrue(rows.contains { $0.label == "DerivedData" })
        XCTAssertFalse(rows.contains { $0.id.hasPrefix("library/Mail/") || $0.id.hasPrefix("library/CloudStorage/") })
        XCTAssertEqual(rows.first?.allocated, 3 * 32768)
        XCTAssertTrue(rows.filter { $0.id.hasPrefix("library/Developer/") }.allSatisfy { $0.allocated == 32768 })
    }

    func testErrorDetailsAndFlatExport() throws {
        let blocked = try file("Library/Application Support/hidden-client/secret").deletingLastPathComponent()
        try file("Library/Application Support/private-file")
        XCTAssertEqual(chmod(blocked.path, 0), 0)
        defer { _ = chmod(blocked.path, 0o700) }
        let output = try Audit.run(.library, in: home.path)
        let issue = try XCTUnwrap(output.report.issues.first)
        XCTAssertEqual(issue.errno, EACCES)
        XCTAssertEqual(issue.operation, "openat")
        XCTAssertTrue(issue.location.hasPrefix("library/Application Support/"))
        XCTAssertEqual(issue.count, 1)
        XCTAssertEqual(output.report.issuesOmitted, 0)
        let lines = try String(contentsOf: output.analyticsURL, encoding: .utf8)
        let nested = try String(contentsOf: output.url, encoding: .utf8)
        for name in ["private-file", "secret", "hidden-client", home.path] {
            XCTAssertFalse(lines.contains(name) || nested.contains(name))
        }
        let entries = lines.split(separator: "\n")
        XCTAssertEqual(entries.count, output.report.rows.count)
        for (line, row) in zip(entries, output.report.rows) {
            let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any])
            XCTAssertEqual(object["scan_id"] as? String, output.report.scanID.uuidString)
            XCTAssertEqual(object["row_id"] as? String, row.id)
            XCTAssertEqual(object["allocated_bytes"] as? Int64, row.allocated)
            XCTAssertEqual(object["age_180d_bytes"] as? Int64, row.older180Days)
            XCTAssertEqual(object["denied"] as? Int, 1)
            XCTAssertTrue(object["change_bytes"] is NSNull)
        }
        XCTAssertEqual(try fm.attributesOfItem(atPath: output.analyticsURL.path)[.posixPermissions] as? Int, 0o600)
    }
}
