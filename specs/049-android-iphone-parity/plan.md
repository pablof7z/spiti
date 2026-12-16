# Android and iPhone parity plan

**Date** December 16, 2026
**Spec** [Android and iPhone parity](spec.md)

## Summary

Reconcile the Android app with the current shared peer and keep its persistent data readable by iPhone. Replace Android's superseded editor and Saved View paths at the owning boundary. Verify each member workflow on a pushed revision, including Android and iPhone observing the same synthetic group's state.

## Technical context

- Kotlin and Jetpack Compose Material 3 in `apps/android/app`, pure JVM models and codecs in `core-domain`, and generated UniFFI Kotlin plus native peer lifecycle in `core-peer`.
- Android min API 29, target 35. M1 host, Pixel 8 Android 15/API 35 ARM64 and Daylight DC-1 Android 13/API 33. iPhone 26+ is the behavioral reference. ARM64 and x86_64 are the app's Android native build ABIs.
- Android private storage holds each peer's workspace, keys, group registry and local preferences. Notes, assets, shared settings, membership and changes converge through the current Rust peer.
- Build the Apple and Android mobile native packages through the existing Cargo/UniFFI scripts. Run host Rust formatting, build and tests through `tools/bazelw`. Run every Android build, JVM test, instrumented scenario and USB deployment on M1 after a Git push and fetch.
- Verify warm navigation and interactive editing with a long synthetic note, repeated group switches and concurrent changes. Record the work seen by the member and the actual stored result on both clients.

## Constitution check

| Principle | Implementation and evidence |
| --- | --- |
| Household Control | Keep group identity and authorization in the shared peer. Revocation checks, distinct hide action and active-group Agent routing are verified in P01, P02 and P09. |
| Privacy | Use app-private storage and explicit system pickers. Test with disposable accounts and record redacted outcomes. Hooks and Telegram delivery continue to run under their shared daemon configuration. |
| Clear ownership | The peer owns synchronization. Kotlin owns UI state and rendering. Follow the shared Markdown and JSON schema with a single codec for each format. |
| Reliable and reversible | Preserve unrecognized data and independent writes. Scope drafts and save operations by group and note. Preserve version/restore behavior and exercise offline retry, inherited locks and archives, and revocation. |
| Real workflows | Verify using launched apps, cross-client reads and writes, refusal and recovery scenarios, and synthetic UI screenshots. Each acceptance row stays open until its matching outcome is observed. |

## Sequence

1. Reconcile Android with master in an isolated worktree. Regenerate the Xcode project to include the shared fixture test. Establish repeatable native, JVM, emulator, Apple and cross-client evidence. Keep release domain association gated on a real signing fingerprint.
2. Port shared group and document semantics ahead of UI. Update group session ownership, member visibility, explicit saves, path identity, and metadata extraction. Probe scope transitions and stale writes with two synthetic groups.
3. Replace legacy Saved View persistence and parsing with file-backed views, per-person pins and the shared filter grammar. Implement contextual route/attachment handling and the integrated Todos, Calendar, Contacts and Kanban behaviors.
4. Use one segmented Android editor session and one document surface. Give native Compose text inputs and Material controls focus ownership. Render interactive structured blocks beside prose, and preserve a draft on failure. Verify with touch, keyboard, screen reader and concurrent peer updates.
5. Wire navigation, Quick Open, palette, Quick Actions and appearance to the same routes, settings and action owners. Verify the compact and tablet layouts and dark/large-text render.
6. Run the full acceptance matrix and implementation Interrogate on the exact candidate. Apply verified findings and rerun. Land through a reviewed revision and verify the installed Android app and interoperating current iPhone.

## Source boundaries

`core-domain` owns the document codec, shared file formats, filters and projections. `core-peer` owns native initialization, peer lifecycle and FFI. `app/state` owns group/route and editor session transitions. `app/ui` uses Compose Material 3 drawers, lists, menus, modal sheets, dialogs and native Android IME/system picker intents. Test the iPhone app through its existing entry points. The integration reuses the established iPhone device icon lookup for Android identities.

The same boundaries satisfy the constitution after design. The owning formats and runtime checks are in [data-model.md](data-model.md), [contracts/parity.md](contracts/parity.md), and [quickstart.md](quickstart.md).
