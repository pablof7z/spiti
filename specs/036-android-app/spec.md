# Feature Specification: Compatible Android App (Spiti+)

> The [Android and iPhone parity audit](../049-android-iphone-parity/spec.md) tracks the current implementation and runtime verification.

**Feature Branch**: `036-android-app`
**Created**: 2026-12-14
**Status**: Planned
**Input**: User request: "I want to have an android version of this app; completely compatible"

## Household Outcome

Household members on Android phones and tablets can join, create, and collaborate in the same Spiti+ household groups as iOS, macOS, and `notes-kind2` peers with full protocol, file-format, and feature parity. Notes, checklists, frontmatter properties, photos, saved views, todos, calendar events, contacts, multi-device pairing, and the shared Household Agent work seamlessly across iOS and Android devices in real time and offline.

## Compatibility & Scope Requirements

1. **Wire & CRDT Compatibility (100% shared core)**:
   - MUST reuse `crates/notes-peer` (Iroh QUIC P2P + Ed25519 + Loro CRDT) via UniFFI Kotlin bindings so Android peers join the exact same `.household.json`, `catalog`, `note/<uuid>`, `assets`, `asset/<uuid>`, `settings`, `settings/<uuid>`, and ephemeral presence rooms as iOS/macOS and `notes-kind2`.
   - MUST support existing invite links (`https://notes.f7z.io/invite#peer.<token>`, `spiti://invite#peer.<token>`) and multi-device pairing links (`https://notes.f7z.io/pair#pair.<token>`, `spiti://pair#pair.<token>`) bidirectionally (iOS ↔ Android).
2. **Markdown, Frontmatter & Settings Compatibility**:
   - MUST read and write line-preserving YAML frontmatter (`Created by`, `Assigned to`, `due`, `date`, `date-range`, `created_at`, `icon`, `pinned`, `lock`, `locked_by`, `type: contact`, `role`, `phone`, `email`, `address`), GFM markdown, hashtags, wikilinks, `@mentions`, directory-relative image links (`assets/yyyyMMdd-<8hex>.jpg`), `.settings.json` (`appearance`, `saved_views_seeded`, `saved_views`), and `.household.json` `auto_hide_properties` without corrupting unknown keys or formatting.
   - MUST enforce page lock (`lock: true`, `locked_by`) and support non-destructive version history (`note_changes` + `restore_note`).
3. **Full User-Facing Feature Parity (Idiomatic Material 3 Android UI)**:
   - Unified navigation drawer (phone) / permanent navigation rail or split pane (tablet) with `Home`, `Agent`, `Views` (`Todos`, `Calendar`, `Contacts`, custom personal/shared views), `Pinned`, `Notes` tree with unseen indicators, group switcher, and profile/settings.
   - Segmented Markdown editor with reading mode (interactive checklists, sinking completed items and their child subtrees, lazy child sub-notes, due dates, mentions) and editing mode (IME toolbar, autocomplete, frontmatter property editor, inline `Key: value` promotion, smart URL paste, photo capture/picker).
   - Dedicated `Todos`, `Calendar` (Month, Week timeline, Agenda, press-and-hold event creation, `.ics` export), `Contacts` (search, tags, Android Contacts import), `Search` / Quick Open, `Settings` (Profile, Groups, Members & Invites, Devices & Pairing, Appearance, Group Properties, Agent), and `Household Agent` (Ed25519-signed HTTP + SSE streaming chat).
4. **Permissions & Data Boundaries**:
   - All group state (`workspace.sqlite`, local JSON files, cached media) stays in Android app-private storage (`context.filesDir`) with cloud backup disabled (`android:allowBackup="false"`).
   - No silent background access to Contacts or Photos: use Android's zero-permission Photo Picker (`PickVisualMedia`) and `PickContact` intent only on explicit user action; request Camera permission only when scanning QR codes or taking a photo.
   - Diagnostic logs MUST omit note bodies, private message contents, and Ed25519 keys.

## Observable Acceptance Scenarios

1. **Cross-Platform Group Join & Live Sync**: An Android device scans an invite QR from an iOS device (or pastes the link), joins the household group, receives all notes/assets/settings, edits a note and toggles a todo while offline, reconnects, and both Android and iOS converge to identical Markdown without data loss.
2. **Bidirectional Multi-Device Pairing**: An existing iOS user pairs a new Android device via `Settings → Devices → Add Device` QR/link (and vice versa); all joined groups, profile name, and avatar transfer cleanly, and revoking the device from either platform immediately blocks sync and Household Agent access.
3. **Segmented Editor, Frontmatter & Lock Parity**: Creating/editing headings, checklists, hashtags, wikilinks, `@mentions`, inline photos, frontmatter properties, and page locks on Android renders identically on iOS and round-trips losslessly.
4. **Views, Todos, Calendar & Contacts Parity**: Creating a shared Saved View, a timed Calendar event, and an imported Contact on Android appears accurately on iOS (and vice versa) with matching filters, dates, and frontmatter.
5. **Household Agent Parity**: Sending a prompt in the Android Agent tab signs requests with the enrolled Ed25519 key, streams SSE deltas and note links, and agent edits appear in note version history with `Agent · <session>` attribution.
