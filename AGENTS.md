# Spiti+

## Git delivery

- Fetch `origin/master` before starting work. Use a separate worktree when the shared checkout has overlapping edits.
- Commit and push your own verified changes promptly. Land ready PRs on `master` so the M1 can test them. Use the same Git remote for fixes developed on the M1.

## Spiti+ for iOS

- Read the [feature spec](specs/002-collaborative-ios-notes/spec.md) and [native UI guide](apps/ios/DESIGN.md) before changing screens or flows. Identify the household member's task, the entry point, what they need to know or do next, and any affected failure or offline states.
- Use [UX Heuristics](.agents/skills/ux-heuristics/SKILL.md) when shaping or reviewing a user flow. Use [iOS HIG Design](.agents/skills/ios-hig-design/SKILL.md) when choosing or reviewing native screen patterns. Apply the checks that fit the task and report what you observed. Use the feature spec for product decisions and Apple's current guidance for platform decisions.
- Start with the guide's SwiftUI patterns. Before adopting an unfamiliar control, modifier, symbol, or material, check Apple's HIG and API availability for the affected devices and the deployment target in `apps/ios/project.yml`.
- Run the [UI review](apps/ios/DESIGN.md#review-a-running-build) on a simulator with synthetic data. Look at the actual screenshots and exercise the changed interaction. Report the scenario, device, OS, appearance, type size, and relevant gaps.
- Edit [project.yml](apps/ios/project.yml) for target, scheme, and source membership changes. Regenerate the checked-in Xcode project with `xcodegen generate --spec apps/ios/project.yml` from the repository root.
