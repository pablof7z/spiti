# Incremental Android parity audit

The audit starts at the recorded `993774e06b` watermark. The first target was `9e7ac431`. Newer master changes to the Path filter and Apple build flow were checked while preparing the Android candidate.

| Evidence | Classification | Android disposition |
|---|---|---|
| `9044d5ec`, M1 `NotesPeerAndroidInstrumentedTest` | Push to Rust | One Tokio-backed LocalNotes export boundary for both sync and presence. Fixed and exercised on M1. |
| `20f7d617`, Spiti+ Standalone Sort Primitive note | Android parity | Preserve ordered clauses in Views and folder settings, apply one sorter, and edit them through one native dialog. |
| `069d50d0`, `937dcf07`, `973b2a68`, DigDig `54978/transcript^0,161-162,647,673` | Android parity | One launcher presentation and command dispatcher with device-local presets and bindings. Retain the active workspace scope and the previous opener shortcut. |
| Spiti+ Inlined Views note, `8f2a802d`, `7efc1f01`, DigDig `54613/transcript^0` and `55233/transcript^0` | Android parity | Resolve embedded Todo Views and Kanban columns from the shared document formats and use checked source edits. |
| Kanban columns that move a note to a folder | Android parity still open | Property edits use a checked write. A column requiring relocation needs a checked workspace move that also preserves links and assets. |
| `802cd36f`, `0d63bf9b`, `a521db8e`, DigDig `55039/transcript^0` | Android parity and shared storage | Use relay-backed mount choices and the provider’s published action shapes. Compare an existing mount’s options under the settings lock before editing. |
| `9d3f0f6b`, DigDig `55169/transcript^654` | Subtractive | The playback plugin is absent on both platforms. Recognize standalone TTS29 links through the normal Android URI handoff. |
| `4a6ed8d7`, `7167b994`, `23e20e1d`, `43cefd11` | Android parity to confirm | Android already has per-folder sort, collapse, and archive. Review contextual navigation and the interaction differences between Apple note-list Views and Android note cards on a running build. |
| `84f8b605`, `a81d6400`, `54c5195f`, `f9eba832`, DigDig `55160/transcript^0,220` | Android parity still open | Remove workflow button chrome already reflected in Android Pad. Live selection, anchor taps, and large text need Android editor integration and device screenshots. |
| `1e0e146f`, DigDig `55062/transcript^0` | Android parity still open | Android conversation actions now follow the provider. A full chat hierarchy and Markdown presentation review is separate from the wire check. |
| `f0d11446`, `47282e95`, `05c4caf4`, `0dce4c78`, `f27b2876`, `c22546c7` | Android parity still open | Review pair typing, Mermaid viewing and editing, and inline links in mixed checklist text against native Compose gestures and focus. |
| `def36260`, `80d608ed`, `cdd94213`, `5240c954`, `77c62c53` | Intentional divergence | Catalyst relaunch, local IPC, AppKit menu bar, and container migration are platform-specific. Keep the existing Android divergence records. |
| `4178ffda`, `e20a852f`, `166946af` | Intentional platform implementation | The shipped hitch collection and performance dashboard are Apple diagnostics. Use native Android tools to measure Android performance. |
| `7dff2a6b`, `17490bf8` | Already addressed upstream | Master includes the Android optional Path depth query wire, evaluator, and UI. Preserve those upstream changes in the integration. |
| `fe1a4ef9` | Android parity | Order by the current synced property types, use their key normalization, and emit the shared property clause for Due Date. Android property editing and filter evaluation still need a separate registry review. |
| DigDig `55195/transcript^34,44,47` | Pending shared design | The planned application-wide plugin activation would change the current shared per-group contract. Keep the shipped contract until the cross-platform design lands. |

The watermark cannot account for remaining behavior gaps by marking them as platform divergences. Track the verified parts of this wave in the delivery note while those gaps are open.
