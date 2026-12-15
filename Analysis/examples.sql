-- Load Analysis/views.sql in this session first.
-- Root rows only. Each child is already included in its parent.
SELECT scope, label, coverage, round(allocated_bytes/1e9, 3) AS gb,
       round(unshared_bytes/1e9, 3) AS unshared_gb, denied, other_errors
FROM disk_latest WHERE parent_id IS NULL
ORDER BY scope, allocated_bytes DESC;

-- Largest disjoint displayed buckets within the current App data scan.
SELECT display_path, round(allocated_bytes/1e9, 3) AS gb,
       round(age_90d_bytes/1e9, 3) AS gb_at_least_90d
FROM disk_latest
WHERE scope = 'protected' AND is_leaf AND coverage = 'complete'
ORDER BY allocated_bytes DESC LIMIT 15;

-- Cumulative columns are nested. Subtract adjacent cutoffs for distinct bands.
SELECT label, allocated_bytes - age_7d_bytes AS under_7d,
       age_7d_bytes - age_30d_bytes AS d7_to_29,
       age_30d_bytes - age_90d_bytes AS d30_to_89,
       age_90d_bytes - age_180d_bytes AS d90_to_179, age_180d_bytes AS d180_plus
FROM disk_latest
WHERE scope = 'caches' AND parent_id IS NULL AND coverage = 'complete'
ORDER BY d180_plus DESC;

-- Historical differences require two complete measurements.
SELECT finished_at, scope, label, coverage, allocated_bytes, observed_delta_bytes, prior_schema
FROM disk_root_history
WHERE scope IN ('protected', 'library')
ORDER BY finished_at DESC, label;

SELECT finished_at, scope, location, operation, errno, occurrences
FROM disk_issues ORDER BY finished_at DESC, occurrences DESC;
