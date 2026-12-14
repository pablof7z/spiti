# Contract: Calendar Event Creation & Workspace Tree Destination Picker

## 1. Persistence Contract
- Entry point: `WorkspaceStore.createNote(inDirectory:title:body:) -> String`
- Inputs:
  - `directory`: `CalendarDestinationPickerModel.normalizeDestinationDirectory(draft.destinationDirectory) ?? ""`
  - `title`: `draft.trimmedTitle`
  - `body`: `try draft.buildMarkdown(calendar: calendar)`
- Output: Relative workspace path (e.g. `trips/athens/dinner.md` or `trips/athens/dinner-2.md` on collision).
- Round-trip invariant: Passing the saved Markdown through `NoteDocument` and `WorkspaceCalendarExtractor.extractItems` MUST yield a `WorkspaceCalendarItem` whose `kind`, `startDate`, `endDate`, and `isAllDay` match `draft`.

## 2. UI Interaction Contract (`CalendarView` + `CalendarEventCreationView`)
- **Regular Week Timed Column**: Drag >= 8 pt vertically -> live translucent selection block with time range -> release opens `.popover` with `CalendarEventDraft` (`kind: .event`, `isAllDay: false`).
- **Regular Week All-Day Band**: Drag >= 8 pt horizontally -> live multi-day highlight -> release opens `.popover` with `CalendarEventDraft` (`kind: .event`, `isAllDay: true`).
- **Regular Month Grid**: Drag >= 8 pt across cells -> live multi-cell highlight -> release opens `.popover` with `CalendarEventDraft` (`kind: .event`, `isAllDay: true`). Tap < 8 pt keeps `selectDayForInspector`.
- **Compact Month Grid**: Drag >= 8 pt across cells -> live multi-cell highlight -> release opens `.sheet` with `CalendarEventDraft`.
- **Toolbar `+` Button (`calendar-new-event-button`) & Empty State `"New Event"` (`calendar-empty-new-event`)**: Always reachable (when `!store.folderUnavailable`), pre-fills `selectedDate` and `activeScope.companionDirectory`.
- **Accessibility Identifiers**:
  - `calendar-new-event-button`
  - `calendar-empty-new-event`
  - `calendar-event-creation-sheet`
  - `calendar-event-kind-picker`
  - `calendar-event-title-field`
  - `calendar-event-destination-button`
  - `calendar-event-destination-search`
  - `calendar-event-notes-field`
  - `calendar-event-cancel-button`
  - `calendar-event-save-button`
