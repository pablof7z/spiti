extension NoteDocument.DocumentKind {
    var defaultSystemIcon: String {
        switch self {
        case .note: return "doc.text"
        case .contact: return "person.crop.circle"
        case .view: return "rectangle.grid.1x2"
        case .template: return "doc.on.doc"
        }
    }

    var typeSpecificSystemIcon: String? { self == .note ? nil : defaultSystemIcon }
    var sidebarContentIconKind: WorkspaceSidebarIconKind? { self == .template ? .template : nil }
}

extension WorkspaceEntrySummary {
    var defaultSystemIcon: String { documentKind.defaultSystemIcon }
    var defaultContentIcon: String? { documentKind.sidebarContentIconKind?.systemImage }
}
