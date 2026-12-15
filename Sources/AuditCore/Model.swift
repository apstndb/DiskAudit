import Foundation

public enum Scope: String, Sendable, Codable, CaseIterable {
    case protected, caches, library

    public var title: String {
        switch self {
        case .protected: "App data"
        case .caches: "Caches"
        case .library: "Library"
        }
    }
}

public enum LaunchPlan: Equatable {
    case interactive, once([Scope]), invalid

    public static let defaults: [Scope] = [.protected, .library, .caches]

    public init(arguments: [String]) {
        if arguments.isEmpty {
            self = .interactive
        } else if arguments.count == 2 && arguments[0] == "--scan" {
            if arguments[1] == "all" { self = .once(Self.defaults) }
            else if let scope = Scope(rawValue: arguments[1]) { self = .once([scope]) }
            else { self = .invalid }
        } else { self = .invalid }
    }
}

struct Target: Sendable {
    let id: String
    let label: String
    let path: String
    init(_ id: String, _ label: String, _ path: String) {
        self.id = id
        self.label = label
        self.path = path
    }
}

extension Scope {
    var targets: [Target] {
        switch self {
        case .protected:
            [
                Target("containers", "App containers", "Library/Containers"),
                Target("groups", "Group containers", "Library/Group Containers"),
                Target("pictures", "Pictures", "Pictures"), Target("trash", "Trash", ".Trash")
            ]
        case .library:
            [Target("library", "User Library", "Library")]
        case .caches:
            [
                Target("go", "Go build", "Library/Caches/go-build"),
                Target("gomod", "Go modules", "go/pkg/mod"),
                Target("goimports", "Go import index", "Library/Caches/goimports"),
                Target("lint", "golangci-lint", "Library/Caches/golangci-lint"),
                Target("sccache", "sccache", "Library/Caches/Mozilla.sccache"),
                Target("npm", "npm", ".npm/_cacache"),
                Target("npx", "npx", ".npm/_npx"),
                Target("brew", "Homebrew", "Library/Caches/Homebrew"),
                Target("mise", "mise", "Library/Caches/mise"),
                Target("gradle", "Gradle", ".gradle/caches"),
                Target("wrapper", "Gradle distributions", ".gradle/wrapper/dists"),
                Target("xcode", "Xcode DerivedData", "Library/Developer/Xcode/DerivedData"),
                Target("swiftpm", "SwiftPM repositories", "Library/Caches/org.swift.swiftpm/repositories"),
                Target("pods", "CocoaPods", "Library/Caches/CocoaPods"),
                Target("pip", "pip", "Library/Caches/pip"),
                Target("uv", "uv", ".cache/uv"),
                Target("pub", "Dart pub", ".pub-cache"),
                Target("cargo", "Cargo registry", ".cargo/registry"),
                Target("cargo-git", "Cargo Git", ".cargo/git"),
                Target("vcpkg", "vcpkg", ".cache/vcpkg/archives"),
                Target("playwright", "Playwright", "Library/Caches/ms-playwright"),
                Target("chrome", "Chrome", "Library/Caches/Google/Chrome"),
                Target("jetbrains", "JetBrains", "Library/Caches/JetBrains")
            ]
        }
    }
}

public struct Counters: Codable, Sendable {
    public internal(set) var denied = 0
    public internal(set) var otherErrors = 0
    public internal(set) var linksSkipped = 0
    public internal(set) var excluded = 0
    public internal(set) var mountsSkipped = 0
    public internal(set) var hardLinks = 0
    public internal(set) var unknownPrivate = 0
    public var errors: Int { denied + otherErrors }
}

public enum Coverage: String, Codable, Sendable {
    case complete, partial, missing, unavailable
}

public struct ScanIssue: Codable, Sendable {
    public let location: String
    public let operation: String
    public let errno: Int32
    public var count: Int
}

public struct Row: Codable, Identifiable, Sendable {
    public let id: String
    public let label: String
    public let parent: String?
    public var coverage: Coverage = .complete
    public var counts = Counters()
    public var allocated: Int64?
    public var unshared: Int64?
    public var older7Days: Int64?
    public var older30Days: Int64?
    public var older90Days: Int64?
    public var older180Days: Int64?
    public var change: Int64?

    init(_ id: String, _ label: String, parent: String? = nil) {
        self.id = id
        self.label = label
        self.parent = parent
    }
}

public struct Report: Codable, Sendable {
    public let scanID: UUID
    public let schema: String
    public let scope: Scope
    public let started: Date
    public let finished: Date
    public let previous: Date?
    public let freeBytes: Int64?
    public let rows: [Row]
    public let issues: [ScanIssue]
    public let issuesOmitted: Int

    static let revision = "disk-audit/v0.2"
    init(scope: Scope, started: Date, rows: [Row], previous: Report?, freeBytes: Int64?,
         issues: [ScanIssue] = [], issuesOmitted: Int = 0) {
        scanID = UUID()
        self.issues = issues
        self.issuesOmitted = issuesOmitted
        schema = Self.revision
        self.scope = scope
        self.started = started
        finished = Date()
        self.freeBytes = freeBytes
        let prior = previous.flatMap {
            $0.schema == Self.revision && $0.scope == scope && $0.finished <= started ? $0 : nil
        }
        self.previous = prior?.finished
        let oldRows = Dictionary(grouping: prior?.rows ?? [], by: \.id)
        self.rows = rows.map { current in
            var row = current
            row.change = nil
            if current.coverage == .complete, let bytes = current.allocated,
               let matches = oldRows[current.id], matches.count == 1,
               let old = matches.first, old.coverage == .complete,
               let previousBytes = old.allocated, previousBytes >= 0 {
                row.change = bytes - previousBytes
            }
            return row
        }
    }
}
