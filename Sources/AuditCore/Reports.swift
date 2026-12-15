import Accounting
import Darwin
import Foundation

public struct ResultFile: Sendable {
    public let report: Report
    public let url: URL
    public var analyticsURL: URL { url.deletingPathExtension().appendingPathExtension("ndjson") }
}

final class Storage {
    enum Access { case scan, history }
    let home: Int32
    private let directory: Int32
    private let folder: URL
    private let access: Access
    static let historyLimit = 32 * 1024 * 1024

    static func accountHome() throws -> String {
        guard getuid() != 0, getuid() == geteuid() else { throw AuditError.home }
        var account = passwd()
        var match: UnsafeMutablePointer<passwd>?
        var buffer = [CChar](repeating: 0, count: 16384)
        return try buffer.withUnsafeMutableBufferPointer { bytes in
            guard getpwuid_r(getuid(), &account, bytes.baseAddress!, bytes.count, &match) == 0,
                  match != nil, let path = account.pw_dir, path[0] == 47 else { throw AuditError.home }
            return String(cString: path)
        }
    }

    init(path: String, profile: Profile = .standard, access: Access = .scan) throws {
        self.access = access
        // macOS rejects combining O_NOFOLLOW_ANY with O_NOFOLLOW (EINVAL).
        let flags = O_DIRECTORY | O_CLOEXEC | O_RDONLY
        let base = open(path, flags | O_NOFOLLOW_ANY)
        var st = stat()
        guard base >= 0, fstat(base, &st) == 0, st.st_uid == getuid() else {
            if base >= 0 { close(base) }
            throw AuditError.home
        }
        var fd = base
        var url = URL(fileURLWithPath: path, isDirectory: true)
        do {
            let components = profile.folders
            for (i, part) in components.enumerated() {
                if access == .scan && mkdirat(fd, part, 0o700) != 0 && errno != EEXIST {
                    throw AuditError.unsafeDestination
                }
                let child = openat(fd, part, flags | O_NOFOLLOW)
                var info = stat()
                guard child >= 0, fstat(child, &info) == 0, info.st_uid == getuid(),
                      info.st_dev == st.st_dev,
                      info.st_mode & (i >= components.count - 2 ? 0o077 : 0o022) == 0 else {
                    if child >= 0 { close(child) }
                    throw AuditError.unsafeDestination
                }
                if fd != base { close(fd) }
                fd = child
                url.appendPathComponent(part, isDirectory: true)
            }
            // Completed files are immutable. History readers may open them
            // while a writer holds the lock for a different scan.
            if access == .scan && flock(fd, LOCK_EX | LOCK_NB) != 0 {
                throw errno == EWOULDBLOCK ? AuditError.busy : AuditError.unsafeDestination
            }
        } catch {
            if fd != base { close(fd) }
            close(base)
            throw error
        }
        home = base
        directory = fd
        folder = url
    }

    deinit {
        close(directory)
        close(home)
    }

    // Never use a persisted target path or label to decide what to scan or publish.
    func previous(_ scope: Scope) -> ResultFile? {
        let copy = openat(directory, ".", O_DIRECTORY | O_RDONLY | O_CLOEXEC)
        guard copy >= 0 else { return nil }
        guard let dir = fdopendir(copy) else { close(copy); return nil }
        defer { closedir(dir) }
        var latest: String?
        while let entry = readdir(dir) {
            guard let raw = audit_name(entry) else { continue }
            let name = String(cString: raw)
            if name.hasPrefix("\(scope.rawValue)-"), name.hasSuffix(".json"),
               name > (latest ?? "") { latest = name }
        }
        guard let name = latest else { return nil }
        let fd = openat(directory, name, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else { return nil }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var st = stat()
        guard fstat(fd, &st) == 0, st.st_mode & S_IFMT == S_IFREG, st.st_nlink == 1,
              st.st_mode & 0o077 == 0, st.st_uid == getuid(), st.st_size <= Self.historyLimit,
              let data = try? file.read(upToCount: Self.historyLimit + 1), data.count == st.st_size else { return nil }
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        guard let report = try? decoder.decode(Report.self, from: data),
              report.scope == scope, report.schema == Report.revision,
              name.hasSuffix("-\(report.scanID.uuidString).json"),
              report.isDisplayable else { return nil }
        let result = ResultFile(report: report, url: folder.appendingPathComponent(name))
        if access == .history {
            var companion = stat()
            guard fstatat(directory, result.analyticsURL.lastPathComponent, &companion, AT_SYMLINK_NOFOLLOW) == 0,
                  companion.st_mode & S_IFMT == S_IFREG, companion.st_nlink == 1,
                  companion.st_mode & 0o077 == 0, companion.st_uid == getuid() else { return nil }
        }
        return result
    }

    func publish(_ report: Report) throws -> ResultFile {
        guard access == .scan else { throw AuditError.write }
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(report)
        guard data.count <= Self.historyLimit else { throw AuditError.write }
        let stamp = Int64(report.finished.timeIntervalSince1970 * 1000)
        let stem = "\(report.scope.rawValue)-\(stamp)-\(report.scanID.uuidString)"
        let name = stem + ".json"
        let lines = stem + ".ndjson"
        let flat = try report.analytics()
        try Task.checkCancellation()
        try stage(data, name + ".part")
        try stage(flat, lines + ".part")
        // The JSON report is the final completion marker for this pair.
        try commit(lines)
        try commit(name)
        return ResultFile(report: report, url: folder.appendingPathComponent(name))
    }

    private func stage(_ data: Data, _ part: String) throws {
        let fd = openat(directory, part, O_CREAT | O_WRONLY | O_EXCL | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw AuditError.write }
        defer { close(fd) }
        try data.withUnsafeBytes { bytes in
            var written = 0
            while written < bytes.count {
                let n = Darwin.write(fd, bytes.baseAddress!.advanced(by: written), bytes.count - written)
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw AuditError.write }
                written += n
            }
        }
        guard fsync(fd) == 0 else { throw AuditError.write }
    }

    private func commit(_ name: String) throws {
        guard renameatx_np(directory, name + ".part", directory, name, UInt32(RENAME_EXCL)) == 0 else {
            throw AuditError.write
        }
    }
}

private extension Report {
    // Validate persisted rows before rendering a hierarchy or adding counts.
    // A truncated tree, cycles or extreme totals must not break the window.
    var isDisplayable: Bool {
        guard !rows.isEmpty, issues.count <= 128, started <= finished,
              finished <= Date(), freeBytes ?? 0 >= 0 else { return false }
        var seen = Set<String>()
        var roots = Set(scope.targets.map(\.id))
        for row in rows {
            guard !row.id.isEmpty, row.id.utf8.count <= 1024,
                  row.id.filter({ $0 == "/" }).count <= 16,
                  row.change != Int64.min,
                  [row.allocated, row.unshared, row.older7Days, row.older30Days,
                   row.older90Days, row.older180Days].allSatisfy({ ($0 ?? 0) >= 0 }),
                  (0...Int(Int32.max)).contains(row.counts.denied),
                  (0...Int(Int32.max)).contains(row.counts.otherErrors) else { return false }
            if let parent = row.parent {
                guard seen.contains(parent), row.id.hasPrefix(parent + "/") else { return false }
            } else if roots.remove(row.id) == nil { return false }
            guard seen.insert(row.id).inserted else { return false }
        }
        return roots.isEmpty
    }
}

public enum Audit {
    static func recent() throws -> [ResultFile] {
        try recent(in: Storage.accountHome(), profile: Profile.bundled())
    }

    static func recent(in home: String, profile: Profile = .standard) throws -> [ResultFile] {
        let reader = try Storage(path: home, profile: profile, access: .history)
        return Scope.allCases.compactMap { reader.previous($0) }
    }

    public static func run(_ scope: Scope, progress: @Sendable (String) -> Void = { _ in }) throws -> ResultFile {
        try run(scope, in: Storage.accountHome(), profile: Profile.bundled(), progress: progress)
    }

    // Test fixtures use a temporary home. No external path is accepted by the app.
    static func run(_ scope: Scope, in home: String, profile: Profile = .standard,
                    progress: @Sendable (String) -> Void = { _ in }) throws -> ResultFile {
        let start = Date()
        let store = try Storage(path: home, profile: profile)
        let previous = store.previous(scope)?.report
        var scanner = try Scanner(home: store.home, now: start, policy: DetailPolicy(profile: profile))
        var rows = [Row]()
        for target in scope.targets {
            try Task.checkCancellation()
            progress(target.label)
            rows += try scanner.scan(target)
        }
        try Task.checkCancellation()
        var fs = statfs()
        let free = fstatfs(store.home, &fs) == 0 ? Int64(fs.f_bavail) * Int64(fs.f_bsize) : nil
        return try store.publish(Report(scope: scope, started: start, rows: rows,
                                        previous: previous, freeBytes: free,
                                        issues: scanner.issues, issuesOmitted: scanner.issuesOmitted))
    }
}
