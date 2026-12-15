import Foundation

// A local profile is copied into the app before signing. It can narrow the
// directory set and label existing entries. It cannot add scan roots.
struct Profile: Sendable {
    private struct Input: Decodable {
        let version: Int
        let reportGroup: String?
        let containers: [String: String]?
        let labels: [String: String]?
        let excludeNames: [String]?
        let excludePrefixes: [String]?
        let excludeSuffixes: [String]?
        let excludeFragments: [String]?
    }

    let containers: [String: String]
    let labels: [String: String]
    let folders: [String]
    private let names: Set<String>
    private let prefixes: [String]
    private let suffixes: [String]
    private let fragments: [String]

    static let standard = Profile()

    private init() {
        containers = [:]
        labels = [:]
        folders = ["DiskAudit", "reports"]
        names = []
        prefixes = []
        suffixes = []
        fragments = []
    }

    static func bundled() throws -> Profile {
        guard let url = Bundle.main.url(forResource: "LocalProfile", withExtension: "json") else {
            return .standard
        }
        do {
            let info = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
            guard info.isRegularFile == true, info.isSymbolicLink != true,
                  let size = info.fileSize, size <= 65536 else { throw AuditError.profile }
            return try Profile(data: Data(contentsOf: url))
        } catch { throw AuditError.profile }
    }

    init(data: Data) throws {
        let keys: Set<String> = ["version", "containers", "labels", "reportGroup", "excludeNames",
                                 "excludePrefixes", "excludeSuffixes", "excludeFragments"]
        guard data.count <= 65536,
              let object = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              Set(object.keys).isSubset(of: keys),
              let input = try? JSONDecoder().decode(Input.self, from: data), input.version == 1
        else { throw AuditError.profile }

        func valid(_ text: String) -> Bool {
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && text.utf8.count <= 128 &&
            !text.contains("/") && !text.contains("\\") && text.rangeOfCharacter(from: .controlCharacters) == nil
        }
        func rules(_ values: [String]?) throws -> [String] {
            let list = values ?? []
            guard list.count <= 64, list.allSatisfy(valid) else { throw AuditError.profile }
            return list.map { $0.lowercased() }
        }
        if let group = input.reportGroup {
            // Exactly one component under ~/tmp, never an absolute or relative path.
            guard group.wholeMatch(of: /[A-Za-z0-9_-]{1,48}/) != nil else { throw AuditError.profile }
            folders = ["tmp", group, "disk-audit", "reports"]
        } else { folders = Self.standard.folders }
        containers = input.containers ?? [:]
        labels = input.labels ?? [:]
        guard containers.count <= 64, labels.count <= 128,
              containers.allSatisfy({ id, title in
                  id.utf8.count <= 128 && id.wholeMatch(of: /[A-Za-z0-9_-]+(\.[A-Za-z0-9_-]+)+/) != nil && valid(title)
              }),
              labels.allSatisfy({ valid($0.key) && valid($0.value) })
        else { throw AuditError.profile }
        names = Set(try rules(input.excludeNames))
        prefixes = try rules(input.excludePrefixes)
        suffixes = try rules(input.excludeSuffixes)
        fragments = try rules(input.excludeFragments)
    }

    func excludes(_ folder: String) -> Bool {
        let name = folder.lowercased()
        return names.contains(name) || prefixes.contains(where: name.hasPrefix) ||
            suffixes.contains(where: name.hasSuffix) || fragments.contains(where: { name.contains($0) })
    }
}
