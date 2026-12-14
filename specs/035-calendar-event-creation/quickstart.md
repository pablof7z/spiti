# Quickstart Validation: Calendar Event Creation

## 1. Automated Guardrails & Unit Tests
From repository root:
```sh
xcodegen generate --spec apps/ios/project.yml
python3 apps/ios/scripts/check-ios-guardrails.py
xcodebuild test -project apps/ios/Spiti.xcodeproj -scheme Spiti \
  -destination 'platform=macOS,variant=Mac Catalyst' \
  -only-testing:SpitiTests/CalendarEventCreationTests \
  -only-testing:SpitiTests/CalendarTests
```
Expected: All `CalendarEventCreationTests` and `CalendarTests` pass with 0 guardrail violations.

## 2. Manual / Live Verification (Mac Catalyst & iPhone)
1. Open Spiti+ → Calendar (`⌘3`).
2. Switch to **Week**: drag vertically from 2:00 PM to 3:30 PM on a day column → verify live selection ghost snaps in 15-minute increments → release → verify floating Apple Calendar-style popover opens with `2:00 PM – 3:30 PM`, autofocused Title, and destination selector defaulted to current scope.
3. Click the destination selector → verify full indented workspace tree appears → type a fuzzy query matching a nested folder/note → select it → verify file path preview updates → Save → verify event appears immediately in the 2:00 PM – 3:30 PM slot and clicking it opens the created Markdown note with `date-range` frontmatter.
4. Switch to **Month**: drag across 3 days → verify spanned cells highlight → release → Save → verify multi-day `date-range` spans all 3 days. Single-click a day → verify Day Inspector still opens normally.
5. Tap `+` in the toolbar (or `"New Event"` in an empty calendar) → switch to `Due` → Save → verify `due:` item renders on Calendar.
