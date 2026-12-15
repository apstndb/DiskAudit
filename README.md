# DiskAudit

DiskAudit is a read-only disk usage viewer for macOS. It measures three fixed scopes in your home directory and writes private JSON and NDJSON reports for local analysis. Compare scans in SwiftUI or query their history with DuckDB.

**Opening the app queues App data, Library and Caches.** While one scan runs, you can browse saved results, queue another scan, use **Run next** to change the order or remove a pending scan. **Cancel current** skips to the next scan. **Cancel all** stops the queue. Both keep completed reports.

DiskAudit reads metadata for scanned files, keeps their contents closed and provides no delete or shell commands. It writes reports and reads its own prior reports for comparisons.

## Build and run

Use macOS 14 or newer and Xcode with Swift 6. The build has no third-party package dependencies.

```sh
make check
```

The final `Staged` line gives the path to a new ad hoc signed app under `.tmp`. Open that bundle in Finder to try it. To keep an installation, copy the reviewed bundle into your home Applications folder. See [local signing](DESIGN.md#local-build) for a developer-signed build. The app runs as the signed-in user.

| Scope | What you can inspect |
| --- | --- |
| App data | App containers, group containers, Pictures and Trash |
| Library | Categories in the user Library, including application support, caches and developer tools |
| Caches | 23 developer tool and browser cache locations |

For a single scope, use the installed app with one of `protected`, `library` or `caches`. Use `all` to run all three and exit.

```sh
open -n -g -W "$HOME/Applications/DiskAudit.app" --args --scan caches
```

Check the timestamp and coverage of the new report. A partial result can undercount usage. If you want to measure protected locations, grant Full Disk Access to the reviewed app in System Settings → Privacy & Security, then quit and reopen it. That grant is broad. Any local process that can launch the app can trigger these fixed scans. Revoke the grant when you no longer need it.

## Understand the results

- Expand large directories to inspect their top 20 subdirectories, the remaining folders and direct files. Unknown directory names use pseudonymous identifiers.
- **Allocated** measures disk blocks. **Unshared** estimates private storage on supported filesystems. Shared blocks, hard links and active writes affect actual recovery.
- The age selector counts bytes last modified at least 7, 30, 90 or 180 days ago. Old data may still be in use.
- A parent includes its children. Library overlaps the other scopes. Never sum all rows or scopes.

## Query a scan

The default output is `~/DiskAudit/reports/`. Once a scan has finished, start DuckDB in this checkout and run the following.

```sql
.read Analysis/views.sql

SELECT label, round(unshared_bytes / 1e9, 2) AS unshared_gb,
       round(age_90d_bytes / 1e9, 2) AS older_gb
FROM disk_latest
WHERE scope = 'caches' AND parent_id IS NULL AND coverage = 'complete'
ORDER BY unshared_bytes DESC;
```

See [more queries](Analysis/examples.sql) for age bands, errors and historical comparisons. Reports can reveal app usage patterns even when names are masked. Keep them, local builds and [optional profiles](DESIGN.md#private-build-profiles) private.

DiskAudit is a pre-release. See [DESIGN.md](DESIGN.md) for measurement boundaries, report formats and known limitations.
