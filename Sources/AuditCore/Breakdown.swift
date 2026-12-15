import CryptoKit
import Darwin
import Foundation

// Opaque labels can be joined between scans on the same disk. Hashing an
// inode and its creation time avoids making names a dictionary-attack target.
func folderToken(_ st: stat) -> String {
    var fields = (UInt64(st.st_ino), Int64(st.st_birthtimespec.tv_sec), Int64(st.st_birthtimespec.tv_nsec))
    return withUnsafeBytes(of: &fields) {
        let alphabet = Array("0123456789abcdef".utf8)
        return String(decoding: SHA256.hash(data: $0).prefix(8).flatMap {
            [alphabet[Int($0 >> 4)], alphabet[Int($0 & 15)]]
        }, as: UTF8.self)
    }
}

private struct Totals {
    var files = 0
    var counts = Counters()
    var bytes: Int64 = 0
    var unshared: Int64 = 0
    var days7: Int64 = 0
    var days30: Int64 = 0
    var days90: Int64 = 0
    var days180: Int64 = 0

    mutating func merge(_ other: Self) {
        bytes += other.bytes
        files += other.files
        unshared += other.unshared
        days7 += other.days7
        days30 += other.days30
        days90 += other.days90
        days180 += other.days180
        counts.denied += other.counts.denied
        counts.otherErrors += other.counts.otherErrors
        counts.linksSkipped += other.counts.linksSkipped
        counts.excluded += other.counts.excluded
        counts.mountsSkipped += other.counts.mountsSkipped
        counts.hardLinks += other.counts.hardLinks
        counts.unknownPrivate += other.counts.unknownPrivate
    }

    func row(_ id: String, _ label: String, parent: String?) -> Row {
        var result = Row(id, label, parent: parent)
        result.counts = counts
        if counts.errors > 0 {
            result.coverage = files == 0 ? .unavailable : .partial
            if files == 0 { return result }
        }
        result.allocated = bytes
        if counts.unknownPrivate == 0 { result.unshared = unshared }
        result.older7Days = days7
        result.older30Days = days30
        result.older90Days = days90
        result.older180Days = days180
        return result
    }
}

private let privateGroups: Set<String> = [
    "Mobile Documents", "CloudStorage", "Mail", "Messages", "Metadata", "Photos", "Safari"
]
private let categories: Set<String> = [
    "Containers", "Group Containers", "Application Support", "Caches", "Developer"
]
private let standardFolders: Set<String> = [
    "Application Support", "Caches", "Logs", "Preferences", "Saved", "Content", "Paks", "Downloads"
]

// Only explicit labels from this vocabulary or a local profile are shown.
private let publicLabels: [String: String] = [
    "go-build": "Go build", "goimports": "Go import index", "golangci-lint": "golangci-lint",
    "Mozilla.sccache": "sccache", "Homebrew": "Homebrew", "mise": "mise",
    "org.swift.swiftpm": "SwiftPM", "repositories": "Repositories", "CocoaPods": "CocoaPods",
    "pip": "pip", "ms-playwright": "Playwright", "Google": "Google", "Chrome": "Chrome",
    "JetBrains": "JetBrains",
    "Xcode": "Xcode", "DerivedData": "DerivedData", "CoreSimulator": "CoreSimulator",
    "Devices": "Devices", "DeviceSupport": "Device support", "iOS DeviceSupport": "iOS device support",
    "Archives": "Archives", "Toolchains": "Toolchains", "DocumentationCache": "Documentation cache",
    "MobileSync": "MobileSync", "Backup": "Backups", "Data": "Data", "Library": "Library",
    "tmp": "Temporary data", "Documents": "Documents", "Cache": "Cache", "Caches": "Caches",
    "Application Support": "Application Support", "Logs": "Logs", "Preferences": "Preferences",
    "Content": "Content", "Saved": "Saved", "Paks": "Paks", "Resources": "Resources",
    "ResourcesCache": "Resource cache", "Resource": "Resource", "Assets": "Assets",
    "Downloads": "Downloads", "StreamingAssets": "Streaming assets", "Persistent": "Persistent",
    "AssetBundles": "Asset bundles", "Audio": "Audio", "Movies": "Movies", "Config": "Config",
    "Game": "Game", "GameData": "Game data", "Client": "Client", "Patch": "Patch",
    "ShaderCache": "Shader cache", "GPUCache": "GPU cache", "CacheStorage": "Cache storage",
    "Service Worker": "Service workers", "Code Cache": "Code cache", "Local Storage": "Local storage"
]

enum Layout: Equatable {
    case opaque, library, containers, namedContainer, data, appLibrary, ranked(Int)
}

struct DetailPolicy {
    var threshold: Int64 = 1_000_000_000
    var limit = 20
    var depth = 5
    var profile: Profile = .standard
}

// A node owns its direct files. Completed children contribute their totals
// exactly once, whether kept, collapsed or moved into the remainder.
final class Bucket {
    let id: String
    let label: String
    let layout: Layout
    let policy: DetailPolicy
    private var direct = Totals()
    private var total = Totals()
    private var fixed: [String: Bucket] = [:]
    private var ranked: [Bucket] = []
    private var rest = Totals()
    private var omitted = 0

    init(_ id: String, _ label: String, _ layout: Layout, _ policy: DetailPolicy) {
        self.id = id
        self.label = label
        self.layout = layout
        self.policy = policy
    }

    private func group(_ key: String, _ title: String, _ layout: Layout) -> Bucket {
        if let current = fixed[key] { return current }
        let child = Bucket(id + "/" + key, title, layout, policy)
        fixed[key] = child
        return child
    }

    // The second return value is the parent that must rank the child on exit.
    // Fixed nodes are accumulated and finalized once, including synthetic groups.
    func descend(_ name: String, _ info: stat) -> (Bucket, Bucket?) {
        let detail = Layout.ranked(policy.depth)
        switch layout {
        case .opaque: return (self, nil)
        case .library:
            if privateGroups.contains(name) { return (group(name, name, .opaque), nil) }
            if categories.contains(name) { return (group(name, name, detail), nil) }
            return group("Other", "Other", detail).descend(name, info)
        case .containers:
            if let title = policy.profile.containers[name] { return (group(name, title, .namedContainer), nil) }
            return group("other", "Other containers", detail).descend(name, info)
        case .namedContainer:
            if name == "Data" { return (group("Data", "App data", .data), nil) }
            return group("Other", "Other", detail).descend(name, info)
        case .data:
            if name == "Library" { return (group("Library", "Library", .appLibrary), nil) }
            if name == "Documents" || name == "tmp" { return (group(name, name, detail), nil) }
            return group("Other", "Other", detail).descend(name, info)
        case .appLibrary:
            if standardFolders.contains(name) { return (group(name, name, detail), nil) }
            return group("Other", "Other", detail).descend(name, info)
        case .ranked(let left):
            let token = folderToken(info)
            let title = policy.profile.containers[name] ?? policy.profile.labels[name] ??
                publicLabels[name] ?? "Folder " + token.prefix(10)
            let layout: Layout = left > 1 ? .ranked(left - 1) : .opaque
            return (Bucket(id + "/d-" + token, String(title), layout, policy), self)
        }
    }

    func accept(_ child: Bucket) {
        child.seal()
        total.merge(child.total)
        if child.total.bytes == 0 && child.total.counts.errors == 0 { return }
        let position = ranked.firstIndex {
            $0.total.bytes < child.total.bytes || ($0.total.bytes == child.total.bytes && $0.id > child.id)
        } ?? ranked.count
        ranked.insert(child, at: position)
        if ranked.count > policy.limit {
            rest.merge(ranked.removeLast().total)
            omitted += 1
        }
    }

    func error(_ code: Int32) {
        if code == EACCES || code == EPERM { direct.counts.denied += 1 }
        else { direct.counts.otherErrors += 1 }
    }

    func skipLink() { direct.counts.linksSkipped += 1 }
    func skipMount() { direct.counts.mountsSkipped += 1 }
    func exclude() { direct.counts.excluded += 1 }

    func add(bytes: Int64, privateBytes: Int64, secondsOld: Int, linked: Bool) {
        direct.files += 1
        direct.bytes += bytes
        if secondsOld >= 7 * 86400 { direct.days7 += bytes }
        if secondsOld >= 30 * 86400 { direct.days30 += bytes }
        if secondsOld >= 90 * 86400 { direct.days90 += bytes }
        if secondsOld >= 180 * 86400 { direct.days180 += bytes }
        if linked { direct.counts.hardLinks += 1 }
        if privateBytes >= 0 && privateBytes <= bytes { direct.unshared += privateBytes }
        else { direct.counts.unknownPrivate += 1 }
    }

    private func seal() {
        total.merge(direct)
        for child in fixed.values {
            child.seal()
            total.merge(child.total)
        }
        if total.bytes < policy.threshold { ranked.removeAll(); omitted = 0 }
    }

    private func rows(parent: String?) -> [Row] {
        var result = [total.row(id, label, parent: parent)]
        for key in fixed.keys.sorted() { result += fixed[key]!.rows(parent: id) }
        for child in ranked { result += child.rows(parent: id) }
        if omitted > 0 {
            result.append(rest.row(id + "/remainder", "Other folders (\(omitted))", parent: id))
        }
        if direct.files > 0 && (!fixed.isEmpty || !ranked.isEmpty) {
            result.append(direct.row(id + "/direct", "Direct files", parent: id))
        }
        return result
    }

    func finish() -> [Row] {
        seal()
        return rows(parent: nil)
    }
}
