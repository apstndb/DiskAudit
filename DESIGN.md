# DiskAudit v0.2.0

Source pre-release for macOS 14 or newer. The UI and report format may change. No stable API is promised.

## Operation

Opening DiskAudit.app queues App data, Library and Caches in that order. Scans run one at a time. Switch tabs to browse the last saved report while a scan runs. Show reports in Finder selects both files. A new result replaces the displayed report for its scope without changing tabs.

Command-R starts or queues the selected scope. If that scope is already waiting behind another, Command-R moves it to the front of the queue. Each scope can wait once, including a repeat of the active scan. Remove from queue drops a pending scan. Cancel current (Escape) lets the next scan start once the worker stops. Cancel all and closing the window discard the in-memory queue and cancel the active scan. Completed reports remain on disk.

For a one-shot scan, launch a new instance through Launch Services and wait for it to exit.

```sh
/usr/bin/open -n -g -W "$HOME/Applications/DiskAudit.app" --args --scan all
```

Replace `all` with `protected`, `library` or `caches` for a single scope. One-shot plans allow cancellation but cannot be extended or reordered. Other arguments disable automatic scanning. Check for new files for every requested scope and inspect coverage. The exit status of open alone does not establish success.

| Scope | Fixed inputs under the signed-in account | Detail |
| --- | --- | --- |
| App data | Library/Containers, Library/Group Containers, Pictures and .Trash | Masked container detail plus optional container labels and standard subfolders from a private build profile. Pictures and Trash only have totals. |
| Caches | 23 developer and browser locations listed in Sources/AuditCore/Model.swift | One fixed root per location plus large-folder detail. Environment overrides are ignored. |
| Library | Library | Allowlisted directory categories with an Other group. Includes both container roots and overlaps Caches. |

For protected locations, the user can select the installed app under System Settings → Privacy & Security → Full Disk Access, then quit and reopen DiskAudit. Run the app directly. No Terminal, shell, interpreter or helper needs a grant for this workflow. Remove the app's access there when no longer needed. Permission decisions remain with the user.

## Boundaries

Full Disk Access is a broad OS grant to the app. The signed program implements scope restrictions. Any local process able to launch the app can trigger these fixed scans. This incurs disk I/O, can cause permission prompts and adds reports. There is no App Sandbox entitlement, daemon, schedule, privilege helper, remote listener, arbitrary command, file preview or cleanup function.

The SwiftUI window invokes AuditCore on a detached task. The home comes from the account database. The scanner opens directory components with no symlink traversal, checks device and inode on descent, uses descriptor-relative metadata calls and never opens regular scanned files for content. It omits symlinks, other volumes, special files, and descendant directory names matching optional profile rules. These name-based exclusions cannot recognize an arbitrarily renamed copy. Reaching the recursion guard at 160 levels records an error.

The only data saved by the scanner is aggregate report history in `~/DiskAudit/reports/` by default. Ownership and POSIX mode checks reject unsafe parent directories. The last two directories are private (0700 on creation). For each scope the app locks the directory and stages two unique 0600 files. It syncs both and atomically publishes each without overwriting. JSON is the final completion marker after NDJSON. An interruption may leave .part files or orphan NDJSON, ignored by the views. There is no automatic rotation. Keep reports private while needed. Even aggregates can reveal app presence and usage patterns.

Each window manages its own queue on the main actor. A worker waits for the report directory lock if another instance is scanning. The wait is cancellable. Order across instances is unspecified. On interactive launch a separate reader checks the latest JSON and its private NDJSON companion for each scope without taking the writer lock. History fills only empty tabs, so late reads cannot replace fresh results.

## Reading disk-audit/v0.2

Timestamps use ISO 8601 UTC. All sizes are bytes, displayed in decimal units. The app sorts by allocated size. Bars are relative to the largest sibling. A child row is already included in its parent. A Direct files row covers files outside the child directories of an expanded node. Do not sum scopes or parent and child rows.

Fixed groups remain visible for comparisons. Within eligible categories and configured container folders, directories of at least 1 GB expand up to five additional levels. Fixed and synthetic categories do not consume that depth. Each expansion retains the largest 20 subdirectories and a combined remainder. Empty, error-free subdirectories are omitted. Pictures, Trash, Mail, Messages, Mobile Documents, CloudStorage, Metadata, Photos and Safari retain category totals only.

Dynamic labels come from a compiled vocabulary and optional bundled configuration. Unknown names use short tokens derived from directory inode and birth time. The row ID includes a longer token and the parent ID. These identifiers are pseudonymous. They allow correlation between scans of this Mac. Replacement or reparenting can change the identity. Remainder membership can change. File names and unrecognized directory names are never exported.

- `allocated` counts regular file blocks times 512. Deduplicate hard links per root. The first path seen gets attribution. Directory and filesystem overhead are outside the measurement.
- `unshared` uses private allocation where supported and conservatively attributes zero to multiply linked files. An unavailable private size drops the estimate for that row and affected ancestors. It cannot predict the effect of deleting a group of clones.
- `older7Days`, `older30Days`, `older90Days` and `older180Days` are cumulative allocated bytes modified at least that many days before scan start, measured to whole seconds. Subtract adjacent cutoffs for distinct bands. Age does not establish safe removal.
- `issues` groups up to 128 distinct masked locations, operations and errno values. An at- token identifies the directory. Its row may be collapsed. File metadata failures identify only the containing directory. Extra events are counted in `issuesOmitted`. Full counters remain available.
- `change` is the allocated byte difference for matching complete rows within a scope and schema. The first v0.2 measurement starts a new baseline. A missing metric is omitted, displayed as a dash. The latest previous JSON is read only if regular, singly linked, owner-private, bounded to 32 MiB and decodable. Its paths and labels never drive a scan.
- `coverage` is complete within the selected policy, partial when some files were measured despite errors, unavailable when errors prevent useful measurement, or missing for an absent target. Inspect denied, otherErrors, linksSkipped, excluded, mountsSkipped, hardLinks and unknownPrivate. A live directory walk can race active writers. Free space is sampled separately at completion.

## Private build profiles

Public builds use an empty profile. The scanner has 23 built-in cache roots, no named app containers and no additional exclusion rules. Add a local JSON file outside the checkout to customize one build. Keep the resulting bundle private because it contains that file.

```json
{
  "version": 1,
  "containers": { "org.example.Editor": "Sample editor" },
  "labels": { "ExampleCache": "Editor cache" },
  "excludeNames": ["Scratch"],
  "excludePrefixes": ["temporary-"],
  "excludeSuffixes": [".archive"],
  "excludeFragments": ["sample-backup"]
}
```

```sh
DISKAUDIT_PROFILE="$HOME/DiskAudit-Profile.json" make check
```

The build packages a regular JSON file and validates it with the app decoder before signing. Only version 1 is supported. Inputs are limited to 64 KiB. The container map is limited to 64 bundle identifiers and the label map to 128 entries. Only use values that may appear in reports. Named containers export their configured ID and title. Labels are matched exactly. Each exclusion list supports up to 64 case-insensitive literal rules on individual descendant directory names. These rules do not change the fixed scan roots or filter regular files.

The optional `reportGroup` field accepts a single word of 1 to 48 ASCII letters, digits, underscores or hyphens. It selects `~/tmp/<group>/disk-audit/reports` instead of the default. No option accepts an arbitrary input path, shell command or output path at runtime. Use a different report group when changing measurement rules. History comparison assumes consistent settings within a group.

## DuckDB

For a nondefault directory set the DuckDB variable with `SET VARIABLE disk_audit_reports = '~/tmp/example/disk-audit/reports';` before loading the views. Once at least one v0.2 pair exists, run these in a DuckDB session from the project directory.

```
.read Analysis/views.sql
.read Analysis/examples.sql
```

The app does not run DuckDB. Each NDJSON line is one measurement keyed by scan_id and row_id. The disk_rows view uses explicit types and requires a completed JSON report. disk_latest keeps the latest v0.2 scan per scope, including partial scans. Use parent_id IS NULL for fixed roots or is_leaf for disjoint displayed buckets within a root. disk_issues reads error details from JSON. disk_root_history also reads v0.1 roots and shows when the schema changed. Cross-version comparisons can reflect measurement differences.

## Upstream constraints & workarounds

- [Apple on macOS file access](https://developer.apple.com/forums/thread/678819) describes discretionary and mandatory access controls. Use a distinct signed application and surface access errors. The app rejects root and never changes System Settings.
- [Darwin getattrlist manual](https://raw.githubusercontent.com/apple-oss-distributions/xnu/main/bsd/man/man2/getattrlist.2) describes the packed metadata response. Sources/Accounting/Accounting.c requests extended attributes, validates the returned mask and inode and treats missing private size as unknown. APFS sharing can change independently of a scan.
- [Hardened Runtime](https://developer.apple.com/documentation/security/hardened-runtime) is enabled at signing. Keep library validation enabled. Use a local Apple Development identity for the installed build and verify with `codesign --verify --strict --deep --verbose=2`. A local development signature does not provide a notarized distribution.

## Local build

Use Xcode and Swift 6. Run `make check` from this directory. It prints a fresh staging path under .tmp and leaves the installation and settings untouched. Only for an authorized install, review the staged bundle, sign it with `codesign --force --options runtime --timestamp=none --sign "$IDENTITY" "$APP"`, verify it and install it in ~/Applications. Verify the installed copy and its bundle identifier `io.github.apstndb.DiskAudit`. A rebuild or signing change can require user approval again.
