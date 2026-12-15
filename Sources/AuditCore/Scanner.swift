import Accounting
import Darwin
import Foundation

struct Scanner {
    let home: Int32
    let device: dev_t
    let now: Int
    let policy: DetailPolicy
    private var seen = Set<ino_t>()
    private(set) var issues = [ScanIssue]()
    private(set) var issuesOmitted = 0

    init(home: Int32, now: Date, policy: DetailPolicy = DetailPolicy()) throws {
        var st = stat()
        guard fstat(home, &st) == 0 else { throw AuditError.home }
        self.home = home
        device = st.st_dev
        self.now = Int(now.timeIntervalSince1970)
        self.policy = policy
    }

    private mutating func record(_ code: Int32, _ operation: String, _ bucket: Bucket, _ dir: stat? = nil) {
        bucket.error(code)
        let location = bucket.id + (dir.map { "/at-" + folderToken($0) } ?? "")
        if let i = issues.firstIndex(where: {
            $0.location == location && $0.operation == operation && $0.errno == code
        }) {
            issues[i].count += 1
        } else if issues.count < 128 {
            issues.append(ScanIssue(location: location, operation: operation, errno: code, count: 1))
        } else { issuesOmitted += 1 }
    }

    mutating func scan(_ target: Target) throws -> [Row] {
        seen.removeAll(keepingCapacity: true)
        let layout: Layout
        switch target.id {
        case "containers": layout = .containers
        case "library": layout = .library
        case "pictures", "trash": layout = .opaque
        default: layout = .ranked(policy.depth)
        }
        let root = Bucket(target.id, target.label, layout, policy)
        var fd = dup(home)
        guard fd >= 0 else { throw AuditError.home }
        var st = stat()
        for part in target.path.split(separator: "/") {
            let child = openat(fd, String(part), O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
            let code = errno
            close(fd)
            guard child >= 0 else {
                if code == ENOENT {
                    var absent = Row(target.id, target.label)
                    absent.coverage = .missing
                    return [absent]
                }
                record(code, "openRoot", root)
                return root.finish()
            }
            let status = fstat(child, &st)
            guard status == 0, st.st_dev == device else {
                let error = status == 0 ? EXDEV : errno
                close(child)
                record(error, "verifyRoot", root)
                return root.finish()
            }
            fd = child
        }
        try walk(fd, directory: st, depth: 0, bucket: root)
        return root.finish()
    }

    // Own the fd on entry. No file contents are opened during enumeration.
    private mutating func walk(_ fd: Int32, directory: stat, depth: Int, bucket: Bucket) throws {
        guard depth < 160, let dir = fdopendir(fd) else {
            let code = depth >= 160 ? ELOOP : errno
            close(fd)
            record(code, depth >= 160 ? "depthLimit" : "fdopendir", bucket, directory)
            return
        }
        defer { closedir(dir) }
        while true {
            try Task.checkCancellation()
            errno = 0
            guard let entry = readdir(dir) else {
                let code = errno
                if code != 0 { record(code, "readdir", bucket, directory) }
                return
            }
            guard let name = audit_name(entry) else { continue }
            if name[0] == 46 && (name[1] == 0 || (name[1] == 46 && name[2] == 0)) { continue }
            var st = stat()
            guard fstatat(fd, name, &st, AT_SYMLINK_NOFOLLOW) == 0 else {
                record(errno, "fstatat", bucket, directory)
                continue
            }
            if st.st_dev != device { bucket.skipMount(); continue }
            switch st.st_mode & S_IFMT {
            case S_IFDIR:
                let label = String(cString: name)
                if policy.profile.excludes(label) { bucket.exclude(); continue }
                let (next, owner) = bucket.descend(label, st)
                let child = openat(fd, name, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
                if child < 0 {
                    record(errno, "openat", next, st)
                } else {
                    var check = stat()
                    let status = fstat(child, &check)
                    if status == 0 && check.st_dev == device && check.st_ino == st.st_ino {
                        try walk(child, directory: check, depth: depth + 1, bucket: next)
                    } else {
                        let code = status == 0 ? ESTALE : errno
                        close(child)
                        record(code, "verifyDirectory", next, st)
                    }
                }
                owner?.accept(next)
            case S_IFLNK: bucket.skipLink()
            case S_IFREG:
                let linked = st.st_nlink > 1
                if linked && !seen.insert(st.st_ino).inserted { continue }
                let bytes = st.st_blocks * 512
                // A multiply linked file may still be referenced outside this root.
                let unshared = linked || bytes == 0 ? 0 : audit_private_size(fd, name, st.st_ino)
                bucket.add(bytes: bytes, privateBytes: unshared,
                           secondsOld: now - st.st_mtimespec.tv_sec, linked: linked)
            default: break
            }
        }
    }
}
