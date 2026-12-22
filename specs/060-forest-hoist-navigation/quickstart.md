# Quickstart Validation: Forest & Hoisted Sidebar Navigation

## Prerequisites

- Working directory: `/Users/pablofernandez/Work/household/.worktrees/forest-hoist-navigation`
- Branch: `feat/forest-hoist-navigation`

## 1. Rust Unit & Integration Tests + Format Check

```sh
tools/bazelw test //...
tools/bazelw build --config=fmt-check //...
```

Verifies:
- `LogicalPath` / `PathResolver` forest semantics (no synthetic `/README.md` super-root; subfolder `<dir>/README.md` preserved).
- `start_page` read/write/validation in root `.settings.json` and fallback resolution.
- Idempotent `README.md -> home.md` migration (clean workspace, colliding `/home`, repeated runs, local-directory checkout no-op).
- `tree_edit` forest root behavior and CLI compatibility.

## 2. Static Guardrails

```sh
python3 apps/ios/scripts/check-ios-guardrails.py
```

(And `python3 apps/android/scripts/check-android-guardrails.py` if any Android files are touched.)

## 3. Targeted iOS / Mac Catalyst Unit & Native UI Hierarchy Tests

```sh
tools/xcode-verify test \
  -project apps/ios/Spiti.xcodeproj \
  -scheme Spiti \
  -configuration Debug \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:SpitiTests/WorkspaceSidebarTreeTests \
  -only-testing:SpitiTests/LayoutNativeUIHierarchyTests \
  -only-testing:SpitiTests/WorkspaceStoreTests
```

Verifies:
- Flat depth-1 sidebar at rest (0 disclosure carets, 0 nested rows in `.notes` snapshot).
- Auto-hoist on entering any top-level container or jumping to a descendant via Search/wikilink.
- Native `UICollectionView` + `UICollectionViewListCell` + `UIButton` breadcrumb header (`<Group Name> > <Container>`) in the live UIKit view hierarchy via `UIHostingController`.
- Tapping `<Group Name>` de-hoists back to the flat top-level forest; tapping `<Container>` opens the container while staying hoisted.
- `Pinned` section stays visible above `Notes` in both unhoisted and hoisted states.
- `start_page` resolution and fallback in `WorkspaceStore`.
