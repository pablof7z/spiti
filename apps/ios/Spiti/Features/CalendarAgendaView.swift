import SwiftUI
import SpitiDesignSystem
import SpitiCore

struct CalendarAgendaView<StatusView: View>: View {
    let items: [WorkspaceCalendarItem]
    let nonMatchingItemIDs: Set<String>
    let selectedDate: Date
    let todayRequest: Int
    let now: Date
    let calendar: Calendar
    let onOpenPage: (String) -> Void
    @ViewBuilder let statusView: () -> StatusView

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let sections = WorkspaceCalendarSnapshot.agendaSections(from: items, calendar: calendar)
        let selectedDay = calendar.startOfDay(for: selectedDate)
        let anchor = sections.first { $0.day >= selectedDay }?.day ?? sections.last?.day

        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 0) {
                    if sections.isEmpty {
                        CalendarAgendaHeading(day: selectedDate, now: now, calendar: calendar)
                            .padding(.horizontal, 16)
                            .padding(.top, 16)
                            .accessibilityIdentifier("calendar-empty-agenda-date")
                    }
                    statusView()
                    ForEach(sections) { section in
                        VStack(alignment: .leading, spacing: 0) {
                            CalendarAgendaHeading(day: section.day, now: now, calendar: calendar)
                                .padding(.bottom, 6)
                            Divider()
                            ForEach(section.items) { item in
                                CalendarAgendaRow(
                                    item: item,
                                    day: section.day,
                                    now: now,
                                    calendar: calendar,
                                    nonMatchingItemIDs: nonMatchingItemIDs,
                                    showsFullRange: true,
                                    onOpenPage: onOpenPage
                                )
                            }
                        }
                        .padding(.horizontal, 16)
                        .padding(.top, 16)
                        .padding(.bottom, 8)
                        .id(section.day)
                    }
                }
            }
            .scrollBounceBehavior(.always)
            .onChange(of: selectedDate, initial: true) {
                if let anchor, anchor != sections.first?.day {
                    proxy.scrollTo(anchor, anchor: .top)
                }
            }
            .onChange(of: todayRequest) {
                if let anchor {
                    withAnimation(reduceMotion ? nil : .default) {
                        proxy.scrollTo(anchor, anchor: .top)
                    }
                }
            }
        }
    }
}

struct CalendarAgendaHeading: View {
    let day: Date
    let now: Date
    let calendar: Calendar

    var body: some View {
        let isToday = calendar.isDate(day, inSameDayAs: now)
        let format = Date.FormatStyle.dateTime.weekday(.wide).month(.abbreviated).day()
        let title = calendar.isDate(day, equalTo: now, toGranularity: .year)
            ? day.formatted(format)
            : day.formatted(format.year())

        Text(isToday ? "\(title) · Today" : title)
            .font(.headline)
            .foregroundStyle(isToday ? HighContrastTint.todayText : .primary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityAddTraits(.isHeader)
    }
}

struct CalendarAgendaRow: View {
    let item: WorkspaceCalendarItem
    let day: Date
    let now: Date
    let calendar: Calendar
    let nonMatchingItemIDs: Set<String>
    var showsFullRange: Bool = false
    let onOpenPage: (String) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let fullRange = showsFullRange && !item.isAllDay && item.isMultiDay(calendar: calendar)
            ? "\(item.startDate.formatted(date: .abbreviated, time: .shortened)) – \(item.endDate.formatted(date: .abbreviated, time: .shortened))"
            : nil
        let isOverdue = false
        let isToday = item.spansDay(now, calendar: calendar)
        let timeColor = CalendarItemStyling.subtitleColor(for: item, isOverdue: isOverdue, isToday: isToday)
        let textLayout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: 4))
            : AnyLayout(HStackLayout(alignment: .top, spacing: 12))

        Button {
            onOpenPage(item.pagePath)
        } label: {
            textLayout {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if let icon = item.icon, WorkspacePath.attachmentKind(for: icon) != .image {
                        Text(icon).accessibilityHidden(true)
                    }
                    Text(item.title)
                        .font(.body.weight(.medium))
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(maxWidth: .infinity, alignment: .leading)

                agendaTime(fullRange: fullRange)
                    .font(.subheadline)
                    .monospacedDigit()
                    .multilineTextAlignment(typeSize.isAccessibilitySize ? .leading : .trailing)
                    .foregroundStyle(timeColor)
            }
            .padding(.leading, 14)
            .padding(.vertical, 8)
            .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2)
                    .fill(CalendarItemStyling.dotColor(for: item, isOverdue: isOverdue))
                    .frame(width: 4)
                    .padding(.vertical, 8)
                    .accessibilityHidden(true)
            }
            .contentShape(Rectangle())
            .opacity(nonMatchingItemIDs.contains(item.id) ? ViewStickyRetention.nonMatchingOpacity : 1)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(fullRange.map { "\(item.title), \($0), \(item.sourceLabel)" }
            ?? item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
        .accessibilityValue(nonMatchingItemIDs.contains(item.id) ? "No longer matches filter" : "")
        .accessibilityHint("Opens page")
        .accessibilityIdentifier("calendar-event-\(item.id)")
    }

    @ViewBuilder
    private func agendaTime(fullRange: String?) -> some View {
        if let fullRange {
            Text(fullRange)
                .fixedSize(horizontal: false, vertical: true)
        } else if !item.isAllDay && !item.isMultiDay(calendar: calendar)
            && calendar.isDate(item.startDate, inSameDayAs: day) {
            VStack(alignment: typeSize.isAccessibilitySize ? .leading : .trailing, spacing: 2) {
                Text(item.startDate.formatted(date: .omitted, time: .shortened))
                    .foregroundStyle(.primary)
                if item.endDate > item.startDate {
                    Text(item.endDate.formatted(date: .omitted, time: .shortened))
                }
            }
            .fixedSize(horizontal: true, vertical: true)
        } else {
            Text(item.timeSubtitle(for: day, relativeTo: now, calendar: calendar))
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
