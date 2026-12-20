# Note templates

A Markdown note with `type: template` can start another note from Launcher or a Path Quick Action. YAML `vars:` supplies free-text prompts before Spiti opens a draft.

## Sub-features

- `author` creates a template and edits, reorders, or removes its variables.
- `launch` fills variables and opens a rendered draft in the chosen location.
- `cancel` dismisses the prompt and leaves the current page and workspace intact.
- `filter` hides placeholders from content Views and finds templates when explicitly requested.

## How to get to it (user POV)

- In Launcher, run **New Template** or set a note's `type` to `template`. Open **Properties → Template Variables** to edit the prompts.
- Run **New from Template** in Launcher, either globally or after selecting a folder scope.
- In Path Quick Action settings, choose a **Template**, configure a destination, and run the action.
- In View filters, open **Type** and enable **Templates** to find template notes.

## Driving it with verify-spiti.sh

Preconditions: Run `verify-spiti.sh doctor` and use a disposable workspace.

- **Author and render** — Run `verify-spiti.sh drive templates --platform ios --config Debug`. The tests cover YAML round trips, variable substitution and Quick Action overrides, draft persistence, and default View exclusion.
- **Cancel and retry on iPhone** — Run `tools/xcode-verify test -project apps/ios/Spiti.xcodeproj -scheme SpitiUIReview -destination "id=$SPITI_REVIEW_SIM" -only-testing:SpitiUIReviewTests/BlockWorkspaceWorkflowTests/testTemplatePromptCancelAndCreateFromCompactLauncher -parallel-testing-enabled NO` with a disposable compact iPhone simulator. Inspect the captured prompt and rendered draft. Repeat in Dark appearance and at an accessibility text size.
- **Check the Mac keyboard** — In a disposable Catalyst workspace, open a template with two variables from a folder and use Return to advance. Press Escape and verify the original pane remains focused. Repeat via a Quick Action configured to open a split. On confirmation, verify the draft opens in the configured split and verify the target file after editing and saving.

## Gotchas

- Confirming the prompt opens a draft. Edit or explicitly save it to check the persisted file.
- An action with a missing or retyped template is unavailable until a valid template is selected.
- Use the exact same candidate revision when comparing standalone search and in-app results.
