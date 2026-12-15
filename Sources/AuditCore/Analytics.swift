import Foundation

extension Report {
    // Flat records for DuckDB. Unknown numeric values must stay SQL NULL.
    func analytics() throws -> Data {
        func nullable<T>(_ value: T?) -> Any {
            if let value { return value }
            return NSNull()
        }
        let clock = ISO8601DateFormatter()
        let common: [String: Any] = [
            "schema_version": schema, "scan_id": scanID.uuidString, "scope": scope.rawValue,
            "started_at": clock.string(from: started), "finished_at": clock.string(from: finished),
            "previous_at": nullable(previous.map(clock.string)), "free_bytes": nullable(freeBytes),
            "issues_omitted": issuesOmitted
        ]
        let parents = Set(rows.compactMap(\.parent))
        var paths: [String: String] = [:]
        var result = Data()
        for row in rows {
            let path: String
            if let parent = row.parent {
                guard let prefix = paths[parent] else { throw AuditError.write }
                path = prefix + " / " + row.label
            } else { path = row.label }
            guard paths.updateValue(path, forKey: row.id) == nil else { throw AuditError.write }
            let counts = row.counts
            let details: [String: Any] = [
                "row_id": row.id, "parent_id": nullable(row.parent),
                "label": row.label, "display_path": path, "depth": row.id.filter { $0 == "/" }.count,
                "is_leaf": !parents.contains(row.id), "coverage": row.coverage.rawValue,
                "allocated_bytes": nullable(row.allocated), "unshared_bytes": nullable(row.unshared),
                "age_7d_bytes": nullable(row.older7Days), "age_30d_bytes": nullable(row.older30Days),
                "age_90d_bytes": nullable(row.older90Days), "age_180d_bytes": nullable(row.older180Days),
                "change_bytes": nullable(row.change), "denied": counts.denied, "other_errors": counts.otherErrors,
                "links_skipped": counts.linksSkipped, "mounts_skipped": counts.mountsSkipped,
                "hard_links": counts.hardLinks, "excluded": counts.excluded, "unknown_private": counts.unknownPrivate
            ]
            result.append(try JSONSerialization.data(withJSONObject: common.merging(details) { _, b in b },
                                                      options: [.sortedKeys, .withoutEscapingSlashes]))
            result.append(10)
        }
        return result
    }
}
