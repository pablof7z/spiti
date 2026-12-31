import CoreTransferable
import Foundation
import UniformTypeIdentifiers

// MARK: - Zero-Permission .ics Exporter (RFC 5545)

public enum ICalendarExporter {
    public static func export(
        items: [WorkspaceCalendarItem],
        viewTitle: String,
        workspaceName: String?,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> Data? {
        guard !items.isEmpty else { return nil }
        var lines: [String] = [
            "BEGIN:VCALENDAR",
            "VERSION:2.0",
            "PRODID:-//Spiti+//Calendar View//EN",
            "CALSCALE:GREGORIAN",
            "X-WR-CALNAME:\(escapeText(viewTitle))",
        ]

        let dtStamp = utcDateTimeString(now)
        for item in items {
            let summary = item.title
            let uidSeed = "\(SpitiWorkspaceAddress.forWorkspaceName(workspaceName).hostString)-\(item.id)"
            let safeSeed = sanitizeUIDComponent(uidSeed)
            let uid = "\(safeSeed)@spiti.app"
            let deepLink = SpitiNoteDeepLink(workspaceName: workspaceName, path: item.pagePath, itemID: item.id)?.url

            lines.append("BEGIN:VEVENT")
            lines.append("UID:\(uid)")
            lines.append("DTSTAMP:\(dtStamp)")
            if item.isAllDay {
                let startDay = calendar.startOfDay(for: item.startDate)
                let endDay = calendar.startOfDay(for: item.endDate)
                let exclusiveEnd = calendar.date(byAdding: .day, value: 1, to: endDay) ?? endDay.addingTimeInterval(86_400)
                lines.append("DTSTART;VALUE=DATE:\(localDateString(startDay, calendar: calendar))")
                lines.append("DTEND;VALUE=DATE:\(localDateString(exclusiveEnd, calendar: calendar))")
            } else {
                lines.append("DTSTART:\(utcDateTimeString(item.startDate))")
                let effectiveEnd = item.endDate > item.startDate
                    ? item.endDate
                    : item.startDate.addingTimeInterval(1800)
                lines.append("DTEND:\(utcDateTimeString(effectiveEnd))")
            }
            lines.append("SUMMARY:\(escapeText(summary))")
            if let deepLink {
                lines.append("URL:\(deepLink.absoluteString)")
            }
            lines.append("DESCRIPTION:\(escapeText("Exported from Spiti+ (\(viewTitle)). Edit in Spiti+."))")
            lines.append("END:VEVENT")
        }

        lines.append("END:VCALENDAR")
        let folded = lines.map(foldLine)
        let payload = folded.joined(separator: "\r\n") + "\r\n"
        return Data(payload.utf8)
    }

    private static func sanitizeUIDComponent(_ raw: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-._"))
        var out = ""
        out.reserveCapacity(raw.count)
        for scalar in raw.unicodeScalars {
            if allowed.contains(scalar) {
                out.unicodeScalars.append(scalar)
            } else {
                out.append(String(format: "_%02X", scalar.value & 0xFF))
            }
        }
        return out.isEmpty ? "item" : out
    }

    /// RFC 5545 §3.1: content lines SHOULD NOT exceed 75 octets excluding CRLF.
    /// Fold on UTF-8 character boundaries using CRLF + single space.
    private static func foldLine(_ line: String) -> String {
        guard line.utf8.count > 75 else { return line }
        var result = ""
        var currentBytes = 0
        var isFirstLine = true
        for ch in line {
            let chBytes = ch.utf8.count
            let limit = isFirstLine ? 75 : 74 // continuation lines start with 1-byte space
            if currentBytes > 0 && currentBytes + chBytes > limit {
                result.append("\r\n ")
                currentBytes = 0
                isFirstLine = false
            }
            result.append(ch)
            currentBytes += chBytes
        }
        return result
    }

    public static func suggestedFilename(for viewTitle: String) -> String {
        let slug = WorkspacePath.slugify(viewTitle.isEmpty ? "calendar" : viewTitle)
        return "\(slug.isEmpty ? "calendar" : slug).ics"
    }

    private static func escapeText(_ raw: String) -> String {
        raw
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
            .replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: ";", with: "\\;")
            .replacingOccurrences(of: ",", with: "\\,")
            .replacingOccurrences(of: "\n", with: "\\n")
    }

    private static func localDateString(_ date: Date, calendar: Calendar) -> String {
        var gregorian = Calendar(identifier: .gregorian)
        gregorian.timeZone = calendar.timeZone
        let comps = gregorian.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d%02d%02d", comps.year ?? 1970, comps.month ?? 1, comps.day ?? 1)
    }

    private static func utcDateTimeString(_ date: Date) -> String {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let comps = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        return String(
            format: "%04d%02d%02dT%02d%02d%02dZ",
            comps.year ?? 1970,
            comps.month ?? 1,
            comps.day ?? 1,
            comps.hour ?? 0,
            comps.minute ?? 0,
            comps.second ?? 0
        )
    }
}

public struct ICalendarExportItem: Transferable {
    public let filename: String
    private let makeData: @Sendable () -> Data

    public init(filename: String, data: Data) {
        self.filename = filename
        self.makeData = { data }
    }

    public init(filename: String, makeData: @escaping @Sendable () -> Data) {
        self.filename = filename
        self.makeData = makeData
    }

    public static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .calendarEvent) { item in
            item.makeData()
        }
        .suggestedFileName { item in
            item.filename
        }
    }
}
