# Quickstart Validation Guide: Content-Less Directory Paths

**Feature**: `052-directory-paths`  
**Date**: 2026-12-17

## Prerequisites

- Repo synced to `origin/master` (`/Users/pablofernandez/Work/household`).
- Python 3 + Xcode with Mac Catalyst / iOS Simulator SDK.
- Bazel (`tools/bazelw`) for Rust `notes-peer` / CLI tests.

## Validation Steps

### 1. Verify `README.md` Boundary Guardrail
```bash
python3 apps/ios/scripts/check-ios-guardrails.py
```
**Expected**: `Spiti iOS guardrails passed.` (including `no-readme-outside-path-layer`).

### 2. Verify iOS / Mac Unit Tests
```bash
xcodebuild test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:SpitiTests/Spec010FeatureTests \
  -only-testing:SpitiTests/HiddenPathsTests \
  -only-testing:SpitiTests/NoteMarkdownTests \
  -only-testing:SpitiTests/WorkspaceStoreTests
```
**Expected**: All tests pass, verifying:
- `projects/spiti/Product/Docs/CLI.md` surfaces `Product` (`projects/spiti/Product.md`) under `Spiti+` and `Docs` (`projects/spiti/Product/Docs.md`) under `Product`, with zero `README.md` paths synthesized.
- `synthesizedDirectoryBody` renders `# Product` + child link `[Docs](Docs.md)` (or relative equivalent).
- Deduplication suppresses duplicates for `[Product](Product.md)`, `[Product](Product)`, `[[Product]]`, and `[[Product|Alias]]`.
- Coexisting `Roadmap.md` + `Roadmap/Q1.md` never emits a phantom directory card.
- Contact-only, archived-only, and hidden-only subtrees are omitted by default.

### 3. Verify Rust `notes-peer` & CLI
```bash
tools/bazelw test //...
```
**Expected**: All host Rust tests pass, confirming creating `/non-existent-path/path1/something` writes only `non-existent-path/path1/something.md` (zero empty ancestor or `README.md` files) and `spiti ls` traverses content-less directories cleanly.

### 4. Interactive Smoke Check (Spiti+ Mac / iOS)
1. Open a synthetic workspace with `projects/spiti/Product/Docs/CLI.md` (no `Product.md` or `Docs.md`).
2. Open `Spiti+` → verify `Product` appears in the child list.
3. Click `Product` → verify title shows **Product**, child list shows **Docs**, and editor does not pop into focus on an empty `Title` placeholder.
4. Click `Docs` → verify title shows **Docs** and child list shows **CLI**.
5. Type a sentence on `Product` → verify `projects/spiti/Product.md` (NOT `Product/README.md`) is created on disk and `Docs` remains listed.
