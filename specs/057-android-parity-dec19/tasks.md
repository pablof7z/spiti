# Tasks

- [x] T001 Audit the parity watermark, current source, Spiti+ notes, and relevant conversations.
- [ ] T002 [US1] Preserve `SortSpec` in compact View JSON, folder settings, and recent search state in `core-domain/src/main/kotlin/io/f7z/spiti/domain/views/`.
- [ ] T003 [US1] Apply the shared ordering primitive in the existing evaluators and Android sort menus. Verify an unrelated View edit retains a foreign compound sort.
- [ ] T004 [US2] Use one launcher and command dispatch lifecycle in `app/src/main/kotlin/io/f7z/spiti/ui/shell/`. Exercise text prompts, mode changes, and launcher dismissal.
- [ ] T005 [US2] Add device-local launcher presets and keymap overrides through existing local storage. Verify a binding against the active workspace and retain the user's current launcher key.
- [ ] T006 [US3] Decode shared inline View and column payloads at the View and Markdown boundaries and preserve malformed source in the Android segmented editor.
- [ ] T007 [US3] Reuse native Todo and Kanban presentation and checked workspace actions inside notes. Verify a synced embed on compact and expanded windows.
- [ ] T008 [P] [US4] Keep existing and unknown Mosaico options and use the shared relay catalog in the Android mount editor. Test an unrelated edit of a mount made on Apple.
- [ ] T009 [P] Recognize standalone TTS29 external links and remove dead Android paths where the Apple removal applies.
- [ ] T010 Run local guardrails and the Android build, JVM, and connected tests on the M1.
- [ ] T011 Verify shared payloads, capture screenshots, check authorized hardware, and sign off the APK before Saved Messages delivery.
- [ ] T012 Land the verified work and update the parity baseline only after the audited range is accounted for.

T002 precedes T003. T004 establishes the state used by T005. T006 establishes the data used by T007. T008 and T009 can run independently. T010 and T011 verify the resulting revision before T012.

- [ ] T013 [P] Consolidate the LocalNotes Tokio-backed UniFFI export in `crates/notes-peer/src/ffi.rs`. Verify with the existing Android peer sync and presence test and host Bazel checks. Complete before T010.
