import SwiftUI
import UIKit

enum CalendarItemStyling {
    @ViewBuilder
    static func itemKindSymbol(for item: WorkspaceCalendarItem, isOverdue: Bool) -> some View {
        switch item.kind {
        case .date:
            Image(systemName: "calendar")
        case .due:
            Image(systemName: isOverdue ? "exclamationmark.circle.fill" : "flag.fill")
        case .dateRange:
            Image(systemName: item.isAllDay ? "calendar" : "clock")
        }
    }

    static func dotColor(for item: WorkspaceCalendarItem, isOverdue: Bool) -> Color {
        switch item.kind {
        case .due:
            return isOverdue ? HighContrastTint.overdueText : HighContrastTint.linkText
        case .date, .dateRange:
            return Color.spitiAccent
        }
    }

    static func subtitleColor(for item: WorkspaceCalendarItem, isOverdue: Bool, isToday: Bool) -> Color {
        switch item.kind {
        case .due:
            if isOverdue { return HighContrastTint.overdueText }
            if isToday { return HighContrastTint.todayText }
            return HighContrastTint.linkText
        case .date, .dateRange:
            return HighContrastTint.secondaryText
        }
    }

    static func pillBackgroundColor(for item: WorkspaceCalendarItem, isOverdue: Bool) -> Color {
        switch item.kind {
        case .due:
            return isOverdue
                ? HighContrastTint.overdueText.opacity(0.15)
                : HighContrastTint.linkText.opacity(0.14)
        case .date, .dateRange:
            return Color.spitiAccent.opacity(0.15)
        }
    }

    static func pillForegroundColor(for item: WorkspaceCalendarItem, isOverdue: Bool) -> Color {
        switch item.kind {
        case .due:
            return isOverdue ? HighContrastTint.overdueText : Color(.label)
        case .date, .dateRange:
            return Color(.label)
        }
    }

    static func hourLabel(_ hour: Int, calendar: Calendar) -> String {
        var comps = DateComponents(year: 2026, month: 1, day: 1, hour: hour, minute: 0)
        comps.calendar = calendar
        let date = calendar.date(from: comps) ?? Date()
        return date.formatted(.dateTime.hour())
    }
}

struct CalendarEventPillView: View {
    let item: WorkspaceCalendarItem
    let day: Date
    let now: Date
    let calendar: Calendar
    let nonMatchingItemIDs: Set<String>
    let onOpenPage: (String) -> Void

    var body: some View {
        let isOverdue = item.isOverdue(relativeTo: now, calendar: calendar)
        let tintColor = CalendarItemStyling.pillBackgroundColor(for: item, isOverdue: isOverdue)
        let textColor = CalendarItemStyling.pillForegroundColor(for: item, isOverdue: isOverdue)

        Button {
            onOpenPage(item.pagePath)
        } label: {
            HStack(spacing: 4) {
                CalendarItemStyling.itemKindSymbol(for: item, isOverdue: isOverdue)
                    .font(.caption2)
                if let timeStr = item.shortTimeLabel(for: day, calendar: calendar), !item.isAllDay {
                    Text(timeStr)
                        .font(.caption2.weight(.semibold))
                        .monospacedDigit()
                        .lineLimit(1)
                }
                Text(item.title)
                    .font(.caption2.weight(.medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .foregroundStyle(textColor)
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .background(
                RoundedRectangle(cornerRadius: 5, style: .continuous)
                    .fill(tintColor)
            )
            .contentShape(Rectangle())
            .opacity(nonMatchingItemIDs.contains(item.id) ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
        .accessibilityHint("Opens page")
        .accessibilityIdentifier("calendar-event-\(item.id)")
    }
}

struct CalendarDragToCreateModifier<Selection>: ViewModifier {
    let coordinateSpace: CoordinateSpace
    let isEnabled: Bool
    let alwaysRequireLongPress: Bool
    let longPressDuration: TimeInterval
    let state: GestureState<Selection?>
    let mapSelection: (_ startLocation: CGPoint, _ location: CGPoint) -> Selection?
    let onEnded: (_ startLocation: CGPoint, _ location: CGPoint) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        if alwaysRequireLongPress {
            content.simultaneousGesture(longPressDragGesture)
        } else {
            content.simultaneousGesture(directDragGesture)
        }
        #else
        content.simultaneousGesture(longPressDragGesture)
        #endif
    }

    private var directDragGesture: some Gesture {
        DragGesture(minimumDistance: 8, coordinateSpace: coordinateSpace)
            .updating(state) { value, active, _ in
                guard isEnabled else { return }
                active = mapSelection(value.startLocation, value.location)
            }
            .onEnded { value in
                guard isEnabled else { return }
                onEnded(value.startLocation, value.location)
            }
    }

    private var longPressDragGesture: some Gesture {
        LongPressGesture(minimumDuration: longPressDuration)
            .sequenced(before: DragGesture(minimumDistance: 0, coordinateSpace: coordinateSpace))
            .updating(state) { value, active, _ in
                guard isEnabled, case .second(true, let drag?) = value else { return }
                active = mapSelection(drag.startLocation, drag.location)
            }
            .onEnded { value in
                guard isEnabled, case .second(true, let drag?) = value else { return }
                onEnded(drag.startLocation, drag.location)
            }
    }
}

extension View {
    func calendarDragToCreate<Selection>(
        in coordinateSpace: CoordinateSpace,
        isEnabled: Bool,
        alwaysRequireLongPress: Bool = false,
        longPressDuration: TimeInterval = 0.2,
        updating state: GestureState<Selection?>,
        selection: @escaping (_ startLocation: CGPoint, _ location: CGPoint) -> Selection?,
        onEnded: @escaping (_ startLocation: CGPoint, _ location: CGPoint) -> Void
    ) -> some View {
        modifier(CalendarDragToCreateModifier(
            coordinateSpace: coordinateSpace,
            isEnabled: isEnabled,
            alwaysRequireLongPress: alwaysRequireLongPress,
            longPressDuration: longPressDuration,
            state: state,
            mapSelection: selection,
            onEnded: onEnded
        ))
    }
}

struct CalendarHourGutterView: View {
    let hours: Range<Int>
    let hourHeight: CGFloat
    let width: CGFloat
    let showsAccessibilityIDs: Bool
    let calendar: Calendar

    var body: some View {
        VStack(spacing: 0) {
            ForEach(hours, id: \.self) { hour in
                hourRow(hour)
            }
        }
        .frame(width: width)
    }

    @ViewBuilder
    private func hourRow(_ hour: Int) -> some View {
        let text = Text(CalendarItemStyling.hourLabel(hour, calendar: calendar))
            .font(.caption2)
            .monospacedDigit()
            .foregroundStyle(HighContrastTint.secondaryText)
            .frame(width: width - 6, height: hourHeight, alignment: .topTrailing)
            .padding(.trailing, 6)
            .id(hour)

        if showsAccessibilityIDs {
            text.accessibilityIdentifier("calendar-hour-\(hour)")
        } else {
            text
        }
    }
}

enum CalendarTimedColumnStyle {
    case week
    case inspector
}

struct CalendarTimedColumnView: View {
    let day: Date
    let blocks: [CalendarTimedBlockLayout]
    let hours: Range<Int>
    let hourHeight: CGFloat
    let isToday: Bool
    let now: Date
    let calendar: Calendar
    let nonMatchingItemIDs: Set<String>
    let style: CalendarTimedColumnStyle
    let isDragEnabled: Bool
    let rootContainerSize: CGSize
    let onOpenPage: (String) -> Void
    let onCreateTimedEvent: ((_ start: Date, _ end: Date, _ anchorRect: CGRect?) -> Void)?

    @State private var columnRootFrame: CGRect?
    @GestureState private var activeDrag: CalendarEventDragSelection?

    private var hourCount: Int {
        max(1, hours.count)
    }

    private var timelineHeight: CGFloat {
        CGFloat(hourCount) * hourHeight
    }

    private var startOffsetMinutes: CGFloat {
        CGFloat(hours.lowerBound * 60)
    }

    var body: some View {
        GeometryReader { geo in
            ZStack(alignment: .topLeading) {
                hourDividers
                currentTimeIndicator
                eventBlocks(in: geo.size.width)
                dragPreview(in: geo.size.width)
            }
            .contentShape(Rectangle())
            .modifier(ColumnInteractionModifier(
                day: day,
                hourHeight: hourHeight,
                calendar: calendar,
                style: style,
                isDragEnabled: isDragEnabled && onCreateTimedEvent != nil,
                activeDrag: $activeDrag,
                onFrameChange: { columnRootFrame = $0 },
                onFinishDrag: { startY, endY in
                    finishTimedDrag(startY: startY, endY: endY)
                }
            ))
        }
    }

    private var hourDividers: some View {
        VStack(spacing: 0) {
            ForEach(hours, id: \.self) { _ in
                VStack(spacing: 0) {
                    Divider().opacity(0.45)
                    Spacer(minLength: 0)
                }
                .frame(height: hourHeight)
            }
        }
    }

    @ViewBuilder
    private var currentTimeIndicator: some View {
        if isToday {
            let comps = calendar.dateComponents([.hour, .minute], from: now)
            let minutes = CGFloat((comps.hour ?? 0) * 60 + (comps.minute ?? 0)) - startOffsetMinutes
            if minutes >= 0 && minutes <= CGFloat(hourCount * 60) {
                let y = (minutes / 60.0) * hourHeight
                HStack(spacing: 0) {
                    Circle()
                        .fill(Color.spitiAccent)
                        .frame(width: 6, height: 6)
                    Rectangle()
                        .fill(Color.spitiAccent)
                        .frame(height: 1.5)
                }
                .offset(x: -3, y: y - 3)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
        }
    }

    @ViewBuilder
    private func eventBlocks(in availableWidth: CGFloat) -> some View {
        ForEach(blocks) { block in
            switch style {
            case .week:
                weekBlockView(block, availableWidth: availableWidth)
            case .inspector:
                inspectorBlockView(block, availableWidth: availableWidth)
            }
        }
    }

    private func weekBlockView(_ layout: CalendarTimedBlockLayout, availableWidth: CGFloat) -> some View {
        let columnWidth = max(0, availableWidth - 4) / CGFloat(max(1, layout.columnCount))
        let x = 2 + CGFloat(layout.column) * columnWidth
        let y = max(0, (CGFloat(layout.startMinute) - startOffsetMinutes) / 60.0 * hourHeight)
        let rawHeight = (CGFloat(layout.endMinute - layout.startMinute) / 60.0) * hourHeight
        let height = min(timelineHeight - y, max(24, rawHeight))

        return Button {
            onOpenPage(layout.item.pagePath)
        } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(layout.item.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                if height >= hourHeight {
                    Text(layout.item.timeSubtitle(for: day, relativeTo: now, calendar: calendar))
                        .font(.caption2)
                        .monospacedDigit()
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .lineLimit(1)
                }
            }
            .padding(.horizontal, 5)
            .padding(.vertical, 3)
            .frame(width: max(0, columnWidth - 2), height: height, alignment: .topLeading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color(.systemBackground))
                    RoundedRectangle(cornerRadius: 6)
                        .fill(Color.spitiAccent.opacity(0.14))
                }
            )
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(Color.spitiAccent)
                    .frame(width: 3)
                    .padding(.vertical, 2)
            }
            .clipped()
            .contentShape(Rectangle())
            .opacity(nonMatchingItemIDs.contains(layout.item.id) ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(layout.item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
        .accessibilityHint("Opens page")
        .accessibilityIdentifier("calendar-event-\(layout.item.id)")
        .offset(x: x, y: y)
    }

    private func inspectorBlockView(_ block: CalendarTimedBlockLayout, availableWidth: CGFloat) -> some View {
        let colCount = CGFloat(max(1, block.columnCount))
        let colWidth = max(40, (availableWidth - 4) / colCount)
        let xOffset = 2 + CGFloat(block.column) * colWidth
        let yOffset = max(0, (CGFloat(block.startMinute) - startOffsetMinutes) / 60.0 * hourHeight)
        let durationMinutes = max(30, block.endMinute - block.startMinute)
        let rawHeight = CGFloat(durationMinutes) / 60.0 * hourHeight
        let blockHeight = min(timelineHeight - yOffset, max(36, rawHeight - 2))
        let isOverdue = block.item.isOverdue(relativeTo: now, calendar: calendar)

        return Button {
            onOpenPage(block.item.pagePath)
        } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(block.item.timeSubtitle(for: day, relativeTo: now, calendar: calendar))
                    .font(.caption2.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(CalendarItemStyling.pillForegroundColor(for: block.item, isOverdue: isOverdue))
                    .lineLimit(1)
                Text(block.item.title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(Color(.label))
                    .lineLimit(2)
                if blockHeight >= 56 {
                    Text(block.item.sourceLabel)
                        .font(.caption2)
                        .foregroundStyle(HighContrastTint.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .frame(width: max(36, colWidth - 4), height: blockHeight, alignment: .topLeading)
            .background(
                ZStack {
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(Color(.secondarySystemGroupedBackground))
                    RoundedRectangle(cornerRadius: 8, style: .continuous)
                        .fill(CalendarItemStyling.pillBackgroundColor(for: block.item, isOverdue: isOverdue))
                }
            )
            .overlay(alignment: .leading) {
                RoundedRectangle(cornerRadius: 2, style: .continuous)
                    .fill(CalendarItemStyling.dotColor(for: block.item, isOverdue: isOverdue))
                    .frame(width: 3.5)
                    .padding(.vertical, 3)
            }
            .contentShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
            .opacity(nonMatchingItemIDs.contains(block.item.id) ? SavedViewStickyRetention.nonMatchingOpacity : 1.0)
        }
        .buttonStyle(.plain)
        .offset(x: xOffset, y: yOffset)
        .accessibilityLabel(block.item.accessibilityDescription(for: day, relativeTo: now, calendar: calendar))
        .accessibilityHint("Opens \(block.item.title)")
        .accessibilityIdentifier("calendar-inspector-event-\(block.item.id)")
    }

    @ViewBuilder
    private func dragPreview(in availableWidth: CGFloat) -> some View {
        if case let .timed(dragDay, anchorMin, currentMin) = activeDrag,
           calendar.isDate(dragDay, inSameDayAs: day) {
            let normalized = CalendarEventDragMath.normalizedTimedRange(
                day: day,
                anchorMinute: anchorMin,
                currentMinute: currentMin,
                calendar: calendar
            )
            let y = (CGFloat(normalized.startMinute) - startOffsetMinutes) / 60.0 * hourHeight
            let height = max(22, (CGFloat(normalized.endMinute - normalized.startMinute) / 60.0) * hourHeight)
            VStack(alignment: .leading, spacing: 1) {
                Text(CalendarEventDragMath.formattedMinuteRange(
                    day: day,
                    startMinute: normalized.startMinute,
                    endMinute: normalized.endMinute,
                    calendar: calendar
                ))
                .font(.caption2.weight(.semibold))
                .monospacedDigit()
                .foregroundStyle(.white)
                Text("New Event")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.white.opacity(0.92))
                    .lineLimit(1)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 3)
            .frame(width: max(20, availableWidth - 4), height: height, alignment: .topLeading)
            .background(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .fill(Color.spitiAccent.opacity(0.82))
            )
            .offset(x: 2, y: y)
            .allowsHitTesting(false)
        }
    }

    private func finishTimedDrag(startY: CGFloat, endY: CGFloat) {
        guard isDragEnabled, let onCreateTimedEvent else { return }
        let anchorMin = CalendarEventDragMath.snappedMinute(forY: startY, hourHeight: hourHeight)
        let currentMin = CalendarEventDragMath.snappedMinute(forY: endY, hourHeight: hourHeight)
        let normalized = CalendarEventDragMath.normalizedTimedRange(
            day: day,
            anchorMinute: anchorMin,
            currentMinute: currentMin,
            calendar: calendar
        )
        var anchor: CGRect?
        if let colRect = columnRootFrame {
            let yOffset = (CGFloat(normalized.startMinute) - startOffsetMinutes) / 60.0 * hourHeight
            let blockHeight = max(24, (CGFloat(normalized.endMinute - normalized.startMinute) / 60.0) * hourHeight)
            let clampedY = max(0, min(rootContainerSize.height - 24, colRect.minY + yOffset))
            anchor = CGRect(
                x: colRect.minX,
                y: clampedY,
                width: colRect.width,
                height: min(blockHeight, max(24, rootContainerSize.height - clampedY))
            )
        }
        onCreateTimedEvent(normalized.start, normalized.end, anchor)
    }
}

private struct ColumnInteractionModifier: ViewModifier {
    let day: Date
    let hourHeight: CGFloat
    let calendar: Calendar
    let style: CalendarTimedColumnStyle
    let isDragEnabled: Bool
    let activeDrag: GestureState<CalendarEventDragSelection?>
    let onFrameChange: (CGRect) -> Void
    let onFinishDrag: (_ startY: CGFloat, _ endY: CGFloat) -> Void

    @ViewBuilder
    func body(content: Content) -> some View {
        if style == .week {
            content
                .accessibilityElement(children: .contain)
                .accessibilityLabel(day.formatted(.dateTime.weekday(.wide).month(.wide).day()))
                .onGeometryChange(for: CGRect.self) { proxy in
                    proxy.frame(in: .named("calendar-root-space"))
                } action: { rect in
                    onFrameChange(rect)
                }
                .calendarDragToCreate(
                    in: .local,
                    isEnabled: isDragEnabled,
                    updating: activeDrag,
                    selection: { startLocation, location in
                        let anchorMin = CalendarEventDragMath.snappedMinute(forY: startLocation.y, hourHeight: hourHeight)
                        let currentMin = CalendarEventDragMath.snappedMinute(forY: location.y, hourHeight: hourHeight)
                        return .timed(day: day, anchorMinute: anchorMin, currentMinute: currentMin)
                    },
                    onEnded: { startLocation, location in
                        onFinishDrag(startLocation.y, location.y)
                    }
                )
        } else {
            content
        }
    }
}
