import Foundation
import SpitiCore

struct TemplateChoice: Identifiable {
    let logicalPath: CanonicalLogicalPath
    let title: String
    let label: String
    let displayPath: String

    var id: CanonicalLogicalPath { logicalPath }

    static func options(from templates: [TemplateSummary]) -> [Self] {
        let counts = Dictionary(grouping: templates) { $0.title.lowercased() }.mapValues(\.count)
        return templates.map { template in
            let duplicateTitle = (counts[template.title.lowercased()] ?? 0) > 1
            let label = duplicateTitle ? "\(template.title) (\(template.displayPath))" : template.title
            return TemplateChoice(
                logicalPath: template.logicalPath,
                title: template.title,
                label: label,
                displayPath: template.displayPath
            )
        }
        .sorted { lhs, rhs in
            let order = lhs.label.localizedCaseInsensitiveCompare(rhs.label)
            if order != .orderedSame { return order == .orderedAscending }
            return lhs.displayPath.localizedCaseInsensitiveCompare(rhs.displayPath) == .orderedAscending
        }
    }
}
