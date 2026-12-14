import SwiftUI

struct CalendarDayInspectorView: View {
    let day: Date
    let allFilteredItems: [WorkspaceCalendarItem]
    let nonMatchingItemIDs: Set<String>
    let layout: CalendarViewLayout
    let now: Date
    let calendar: Calendar
    let onStepDay: (Int) -> Void
    let onClose: () -> Void
    let onOpenWeek: () -> Void
    let onOpenPage: (String) -> Void

    var body: some View {
        let dayKey = calendar.startOfDay(for: day)
        let buckets = WorkspaceCalendarSnapshot.dayBuckets(for: [dayKey], from: allFilteredItems, calendar: calendar)
        let dayItems = buckets[dayKey] ?? []
        let isToday = calendar.isDate(dayKey, inSameDayAs: now)
        let allDayItems = dayItems.filter { $0.isEffectivelyAllDay(on: dayKey, calendar: calendar) }
        let timedItems = dayItems.filter { !$0.isEffectivelyAllDay(on: dayKey, calendar: calendar) }
        let timedBlocks = WorkspaceCalendarSnapshot.overlapLayout(for: timedItems, on: dayKey, calendar: calendar)

        VStack(spacing: 0) {
            inspectorHeader(dayKey: dayKey, itemCount: dayItems.count, isToday: isToday)

            Divider()

            if dayItems.isEmpty {
                emptyState(dayKey: dayKey)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        if !allDayItems.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("All-Day & Due")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                    .textCase(.uppercase)

                                VStack(spacing: 8) {
                                    ForEach(allDayItems) { item in
                                        itemCard(item: item, day: dayKey)
                                    }
                                }
                            }
                        }

                        if !timedBlocks.isEmpty {
                            VStack(alignment: .leading, spacing: 8) {
                                Text("Schedule")
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(HighContrastTint.secondaryText)
                                    .textCase(.uppercase)

                                scheduleTimeline(day: dayKey, blocks: timedBlocks, isToday: isToday)
                            }
                        }
                    }
                    .padding(16)
                }
            }
        }
        .background(Color(.systemGroupedBackground))
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("calendar-day-inspector")
    }

    private func inspectorHeader(dayKey: Date, itemCount: Int, isToday: Bool) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .center, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(dayKey.formatted(.dateTime.weekday(.wide)))
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(isToday ? HighContrastTint.todayText : HighContrastTint.secondaryText)
                        if isToday {
                            Text("Today")
                                .font(.caption2.weight(.semibold))
                                .foregroundStyle(Color.white)
                                .padding(.horizontal, 6)
                                .padding(.vertical, 1.5)
                                .background(Capsule().fill(Color.spitiAccent))
                        }
                    }
                    Text(dayKey.formatted(.dateTime.month(.wide).day().year()))
                        .font(.title3.bold())
                        .foregroundStyle(Color(.label))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityIdentifier("calendar-inspector-title")
                }

                Spacer(minLength: 4)

                HStack(spacing: 2) {
                    Button {
                        onStepDay(-1)
                    } label: {
                        Image(systemName: "chevron.left")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(.label))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Previous day")
                    .accessibilityIdentifier("calendar-inspector-prev-day")

                    Button {
                        onStepDay(1)
                    } label: {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(Color(.label))
                            .frame(width: 28, height: 28)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Next day")
                    .accessibilityIdentifier("calendar-inspector-next-day")
                }
                .background(
                    RoundedRectangle(cornerRadius: 7, style: .continuous)
                        .fill(Color(.secondarySystemFill))
                )

                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(Color(.secondarySystemFill)))
                        .contentShape(Circle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Close day sidebar")
                .accessibilityIdentifier("calendar-inspector-close")
            }

            HStack(spacing: 8) {
                Text(itemCount == 0 ? "No scheduled items" : "\(itemCount) \(itemCount == 1 ? "item" : "items")")
                    .font(.footnote)
                    .foregroundStyle(HighContrastTint.secondaryText)
                Spacer(minLength: 4)
                if layout == .month {
                    Button(action: onOpenWeek) {
                        Label("Open Week", systemImage: "calendar.day.timeline.left")
                            .font(.footnote.weight(.medium))
                            .foregroundStyle(HighContrastTint.accent)
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("calendar-inspector-open-week")
                }
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 12)
        .background(Color(.secondarySystemGroupedBackground))
    }

    private func emptyState(dayKey: Date) -> some View {
        VStack(spacing: 12) {
            Spacer(minLength: 24)
            Image(systemName: "calendar")
                .font(.system(size: 32, weight: .light))
                .foregroundStyle(HighContrastTint.secondaryText)
                .accessibilityHidden(true)
            Text("No Events")
                .font(.headline)
                .foregroundStyle(Color(.label))
            Text("Nothing scheduled for \(dayKey.formatted(.dateTime.month(.abbreviated).day())).")
                .font(.subheadline)
                .foregroundStyle(HighContrastTint.secondaryText)
                .multilineTextAlignment(.center)
            Spacer(minLength: 24)
        }
        .padding(.horizontal, 20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }

    private func itemCard(item: WorkspaceCalendarItem, day: Date) -> some View {
        let isOverdue = item.isOverdue(relativeTo: now, calendar: calendar)
        let accentBarColor = CalendarItemStyling.dotColor(for: item, isOverdue: isOverdue)

        return Button {
            onOpenPage(item.pagePath)
        } label: {
            HStack(alignment: .top, spacing: 10) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(accentBarColor)
                    .frame(width: 3.5)

                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: 5) {
                        CalendarItemStyling.itemKindSymbol(for: item, isOverdue: isOverdue)
                            .font(.caption)
                            .foregroundStyle(CalendarItemStyling.pillForegroundColor(for: item, isOverdue: isOverdue))
                        Text(item.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(Color(.label))
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                    }

                    HStack(spacing: 6) {
                        Text(item.timeSubtitle(for: day, relativeTo: now, calendar: calendar))
                            .font(.caption.weight(isOverdue ? .semibold : .regular))
                            .foregroundStyle(isOverdue ? HighContrastTint.overdueText : HighContrastTint.secondaryText)
                        Text("·")
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .accessibilityHidden(true)
                        Text(item.sourceLabel)
                            .font(.caption)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .lineLimit(1)
                    }

                    if !item.effectiveTags.isEmpty {
                        HStack(spacing: 4) {
                            ForEach(item.effectiveTags.sorted().prefix(3), id: \.self) { tag in
                                Text("#\(tag)")
                                    .font(.caption2.weight(.medium))
                                    .foregroundStyle(HashtagColor.color(for: tag))
                            }
                        }
                    }
                }

                Spacer(minLength: 4)

                Image(systemName: "chevron.right")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(Color(.tertiaryLabel))
                    .padding(.top, 3)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(Color(.secondarySystemGroupedBackground))
            )
            .contentShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            .opacity(nonMatchingItemIDs.contains(item.id) ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
        .accessibilityHint("Opens \(item.title)")
        .accessibilityIdentifier("calendar-inspector-event-\(item.id)")
    }

    private func scheduleTimeline(
        day: Date,
        blocks: [CalendarTimedBlockLayout],
        isToday: Bool
    ) -> some View {
        let hourHeight: CGFloat = 56
        let timeGutterWidth: CGFloat = 46
        let minMinute = blocks.map(\.startMinute).min() ?? (8 * 60)
        let maxMinute = blocks.map(\.endMinute).max() ?? (18 * 60)
        let startHour = max(0, (minMinute / 60) - 1)
        let endHour = min(24, max((maxMinute + 59) / 60 + 1, startHour + 6))
        let hourRange = startHour..<endHour
        let timelineHeight = CGFloat(max(1, hourRange.count)) * hourHeight

        return HStack(alignment: .top, spacing: 0) {
            CalendarHourGutterView(
                hours: hourRange,
                hourHeight: hourHeight,
                width: timeGutterWidth,
                showsAccessibilityIDs: false,
                calendar: calendar
            )

            CalendarTimedColumnView(
                day: day,
                blocks: blocks,
                hours: hourRange,
                hourHeight: hourHeight,
                isToday: isToday,
                now: now,
                calendar: calendar,
                nonMatchingItemIDs: nonMatchingItemIDs,
                style: .inspector,
                isDragEnabled: false,
                rootContainerSize: .zero,
                onOpenPage: onOpenPage,
                onCreateTimedEvent: nil
            )
            .frame(maxWidth: .infinity, minHeight: timelineHeight, maxHeight: timelineHeight)
        }
        .padding(.vertical, 8)
        .padding(.horizontal, 6)
        .background(
            RoundedRectangle(cornerRadius: 10, style: .continuous)
                .fill(Color(.secondarySystemGroupedBackground))
        )
    }
}
