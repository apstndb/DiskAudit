-- Set the disk_audit_reports variable first for a custom report directory.
-- Run in a local DuckDB session. TEMP views leave the scanned data in place.
-- Read explicit types so an all-null column never becomes a string.
CREATE OR REPLACE TEMP VIEW disk_reports AS
SELECT schema AS schema_version, scope, scanID AS scan_id, started AS started_at,
       finished AS finished_at, freeBytes AS free_bytes, issuesOmitted AS issues_omitted,
       issues, rows AS measurements
FROM read_json(coalesce(getvariable('disk_audit_reports'), '~/DiskAudit/reports') || '/*.json', format='unstructured',
    maximum_object_size=33554432, columns={
    schema:'VARCHAR', scope:'VARCHAR', scanID:'VARCHAR',
    started:'TIMESTAMPTZ', finished:'TIMESTAMPTZ', freeBytes:'BIGINT', issuesOmitted:'INTEGER',
    issues:'STRUCT(location VARCHAR, operation VARCHAR, errno INTEGER, count BIGINT)[]',
    rows:'STRUCT(id VARCHAR, parent VARCHAR, label VARCHAR, coverage VARCHAR, allocated BIGINT, unshared BIGINT, older30Days BIGINT)[]'
})
WHERE schema IN ('disk-audit/v0.1', 'disk-audit/v0.2');

-- A matching JSON report marks completion of each NDJSON export.
CREATE OR REPLACE TEMP VIEW disk_rows AS
SELECT r.*
FROM read_ndjson(coalesce(getvariable('disk_audit_reports'), '~/DiskAudit/reports') || '/*.ndjson', columns={
    schema_version:'VARCHAR', scan_id:'VARCHAR', scope:'VARCHAR', started_at:'TIMESTAMPTZ',
    finished_at:'TIMESTAMPTZ', previous_at:'TIMESTAMPTZ', free_bytes:'BIGINT',
    row_id:'VARCHAR', parent_id:'VARCHAR', label:'VARCHAR', display_path:'VARCHAR',
    depth:'INTEGER', is_leaf:'BOOLEAN', coverage:'VARCHAR', allocated_bytes:'BIGINT',
    unshared_bytes:'BIGINT', age_7d_bytes:'BIGINT', age_30d_bytes:'BIGINT',
    age_90d_bytes:'BIGINT', age_180d_bytes:'BIGINT', change_bytes:'BIGINT',
    denied:'BIGINT', other_errors:'BIGINT', links_skipped:'BIGINT', mounts_skipped:'BIGINT',
    hard_links:'BIGINT', excluded:'BIGINT', unknown_private:'BIGINT', issues_omitted:'BIGINT'
}) AS r
SEMI JOIN disk_reports AS m USING (scan_id, scope, schema_version);

CREATE OR REPLACE TEMP VIEW disk_latest AS
SELECT * FROM disk_rows
QUALIFY dense_rank() OVER (PARTITION BY scope ORDER BY finished_at DESC, scan_id DESC) = 1;

CREATE OR REPLACE TEMP VIEW disk_issues AS
SELECT scan_id, scope, finished_at, e.location, e.operation, e.errno, e.count AS occurrences
FROM disk_reports, UNNEST(issues) AS t(e);

-- Comparable fixed roots from both versions. Never add overlapping scopes.
CREATE OR REPLACE TEMP VIEW disk_root_history AS
WITH roots AS (
    SELECT schema_version, scope, scan_id, finished_at, r.id AS row_id, r.label, r.coverage,
           r.allocated AS allocated_bytes, r.unshared AS unshared_bytes, r.older30Days AS age_30d_bytes
    FROM disk_reports, UNNEST(measurements) AS t(r)
    WHERE r.parent IS NULL
)
SELECT *, lag(schema_version) OVER series AS prior_schema,
       CASE WHEN coverage = 'complete' AND lag(coverage) OVER series = 'complete'
            THEN allocated_bytes - lag(allocated_bytes) OVER series END AS observed_delta_bytes
FROM roots
WINDOW series AS (PARTITION BY scope, row_id ORDER BY finished_at, scan_id);
