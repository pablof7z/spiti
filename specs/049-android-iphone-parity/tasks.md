# Tasks

- [x] P001 Reconcile `origin/036-android-app` with master and verify the native toolchain, shared fixture build, JVM and emulator suites on the pushed SHA. Verified at `9a412e4` on M1.
- [x] P002 Replace misleading Layer 5 reporting in `scripts/verify-cross-platform-sync.sh` with a reproducible synthetic iPhone ↔ Android exchange, isolated test devices, failure propagation and separate baseline evidence. Verified at `7ba5e8c` on M1.
- [ ] P003 Apply current peer group ownership, inactive sync, scoped drafts, profile propagation, device pairing and revocation in `core-peer/` and `WorkspaceStore.kt`. Verify with two independent groups.
- [ ] P004 Implement hidden roster semantics, settings and group-switch UX across native mappings, display and pickers. Verify hide/unhide separately from removal.
- [ ] P005 Match canonical paths, titles, breadcrumbs, unread indicators, search operators and native palette/shortcuts in `core-domain/` and `ui/shell/`.
- [ ] P006 Implement file-backed view definitions, one-level overlays, atomic per-member pin updates and compact shared filters in `core-domain/` and `WorkspaceStore.kt`. Verify Swift and Kotlin decoding and access to custom views and pins after an in-place Android upgrade.
- [ ] P007 Add attached route history, Page Settings, view CRUD and Kanban in `ui/views/` and `ui/shell/`. Verify column fold, first match, fallback, move and creation data.
- [ ] P008 Implement archive metadata and actions, preserve lock/restore semantics through note, todo, calendar and search surfaces. Verify inherited archive and recovery.
- [ ] P009 Replace Android's mode switch with the always-live `ui/editor/` document and focus owner. Verify widgets, block transitions, IME, media and Markdown round-trip.
- [ ] P010 Wire explicit save markers into durable draft flush, and verify offline, retry and Agent paths against the daemon and current peer.
- [ ] P011 Complete native Calendar destination, DST, export, opt-in calendar mirroring and Contact detail behavior in `core-domain/` and `ui/views/`. Verify exact displayed, mirrored and exported values.
- [ ] P012 Implement shared path Quick Actions and Android touch/keyboard entry points. Verify scopes, templates, settings and access checks.
- [ ] P013 Verify all P01–P10 outcomes through the normal app workflows on M1, review the final diff with Interrogate, maintain verification coverage and deliver a verified master revision. Exercise an installed Daylight app and record App Links association status.
