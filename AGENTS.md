# DiskAudit

Local macOS utility, pre-release v0.2.0. Read DESIGN.md and TODO.md before changing behavior.

- Keep launch-time scans cancellable and limited to compiled scopes. One-shot launches accept only the fixed scan plan. No arbitrary paths, scripts, subprocesses, plugins, network requests, file previews, deletion or background agent. Never run as root.
- Keep the scan read-only and restrict file content reads to the app's bundled profile and own report history. Use directory descriptors and reject symlink traversal. Keep raw scanned names and paths out of the UI, logs and JSON.
- Keep fixed scan roots in Model.swift. Use synthetic data for tests and examples. Never commit local profiles. Review changes to scope with the user.
- Keep reports private. No signing secrets, identity hashes, artifacts or local reports in source control.
- Run `make test` for the synthetic suite and `make check` for tests, a release build, plist validation, icon generation and signature verification. Capture output and check the exit code. Tests need a writable macOS volume and the clone assertion needs APFS. For analysis changes, run Analysis/views.sql followed by Analysis/examples.sql in one DuckDB session with authorized reports.
- Test with fixtures first. A live scan, any grant in System Settings, installation and signing are separate operations. The build uses an ad hoc signature for validation only. Never automate privacy settings.
- Preserve the bundle ID and team on authorized local updates. Verify the installed copy. Update DESIGN.md and TODO.md for scope, schema and verification changes.
