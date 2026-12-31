import SwiftUI
import SpitiDesignSystem
import UIKit
import SpitiCore

struct NotePropertiesInspectorView: View {
    let source: String
    let roster: HouseholdRoster?
    let isContact: Bool
    var isReadOnly: Bool = false
    var allowsArchiving: Bool = true
    var pageIcon: String? = nil
    var pageIconImage: UIImage? = nil
    var workspacePropertyKeys: [String] = []
    var hiddenEditablePropertyKeys: Set<String> = []
    var propertyRegistry: PropertyRegistry = .empty
    var workspacePaths: [String] = []
    var readOnlyMetadataFields: [PathMetadataField] = []
    var isSheetPresentation: Bool = false
    var onChangePropertyType: ((String, PropertyType) -> Void)? = nil
    var onOpenPath: ((String) -> Void)? = nil
    let onSaveIcon: (String?) throws -> Void
    let onChange: (WorkspacePropertyMutation) throws -> NotePropertiesView.ChangeReceipt
    let onDismiss: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize
    @ScaledMetric(relativeTo: .subheadline) private var iconKeyWidth: CGFloat = 92
    @State private var showsIconEditor = false
    @State private var showsTemplateVariablesEditor = false

    private var parsedDocument: NoteDocument {
        NoteDocument(source)
    }

    private var showsTemplateVariablesRow: Bool {
        parsedDocument.isTemplate && parsedDocument.canEditStructuredProperties
    }

    private var iconText: String? {
        pageIcon.flatMap {
            $0.isEmpty || WorkspacePath.attachmentKind(for: $0) == .image ? nil : $0
        }
    }

    private var hasIcon: Bool {
        pageIconImage != nil || iconText != nil
    }

    private var showsIconRow: Bool {
        !isReadOnly || hasIcon
    }

    private var effectiveKeyColumnWidth: CGFloat {
        PropertyPanelMetrics.isMac ? min(max(82, iconKeyWidth * 0.88), 96) : min(max(84, iconKeyWidth * 0.9), 100)
    }

    var body: some View {
        Group {
            if isSheetPresentation {
                NavigationStack {
                    ScrollView {
                        inspectorSections
                            .padding(.horizontal, 16)
                            .padding(.vertical, 12)
                    }
                    .scrollDismissesKeyboard(.interactively)
                    .background(Color(uiColor: .systemGroupedBackground))
                    .navigationTitle("Properties")
                    .navigationBarTitleDisplayMode(.inline)
                    .toolbar {
                        ToolbarItem(placement: .confirmationAction) {
                            Button("Done", action: onDismiss)
                                .accessibilityIdentifier("note-properties-close")
                        }
                    }
                }
                .presentationDetents([.medium, .large])
                .presentationDragIndicator(.visible)
            } else {
                ScrollView {
                    inspectorSections
                        .padding(.horizontal, 14)
                        .padding(.vertical, 12)
                }
                .scrollDismissesKeyboard(.interactively)
                .scrollEdgeEffectStyle(.soft, for: [.top, .bottom])
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            }
        }
        .sheet(isPresented: $showsIconEditor) {
            NoteIconEditor(icon: pageIcon, onSave: onSaveIcon)
        }
        .sheet(isPresented: $showsTemplateVariablesEditor) {
            TemplateVariablesEditorSheet(
                variables: parsedDocument.templateVariables,
                isReadOnly: isReadOnly,
                onSave: { updated, previous in
                    guard case .templateVariables(let saved) = try onChange(.setTemplateVariables(updated, replacing: previous)) else {
                        throw NoteDocument.EditError.unavailable
                    }
                    return saved
                }
            )
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("note-properties-inspector")
    }

    @ViewBuilder
    private var inspectorSections: some View {
        VStack(alignment: .leading, spacing: isSheetPresentation ? 14 : 10) {
            if !isSheetPresentation {
                Text("Properties")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(HighContrastTint.secondaryText)
                    .padding(.bottom, 2)
            }

            if showsIconRow {
                sectionContainer(verticalPadding: 8, showsSidebarDividerAfter: true) {
                    iconRow
                }
            }

            if showsTemplateVariablesRow {
                sectionContainer(verticalPadding: 8, showsSidebarDividerAfter: true) {
                    templateVariablesRow
                }
            }

            sectionContainer(verticalPadding: 10, showsSidebarDividerAfter: false) {
                InlinePropertiesPanel(
                    source: source,
                    roster: roster,
                    isContact: isContact,
                    isReadOnly: isReadOnly,
                    allowsArchiving: allowsArchiving,
                    workspacePropertyKeys: workspacePropertyKeys,
                    hiddenEditablePropertyKeys: hiddenEditablePropertyKeys,
                    propertyRegistry: propertyRegistry,
                    workspacePaths: workspacePaths,
                    layoutStyle: .inspector,
                    onChangePropertyType: onChangePropertyType,
                    onOpenPath: onOpenPath,
                    onChange: { _ = try onChange($0) },
                    onHide: onDismiss
                )
            }

            if !readOnlyMetadataFields.isEmpty {
                if !isSheetPresentation {
                    Divider()
                        .opacity(0.45)
                        .padding(.top, 4)
                }

                sectionContainer(verticalPadding: 10, showsSidebarDividerAfter: false) {
                    VStack(alignment: .leading, spacing: isSheetPresentation ? 6 : 10) {
                        Text("Info")
                            .font(isSheetPresentation ? .footnote.weight(.semibold) : .subheadline.weight(.semibold))
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .padding(.bottom, 2)
                        readOnlyMetadataSection
                    }
                    .accessibilityIdentifier("note-properties-info-section")
                }
            }
        }
    }

    @ViewBuilder
    private func sectionContainer<Content: View>(
        verticalPadding: CGFloat,
        showsSidebarDividerAfter: Bool,
        @ViewBuilder content: () -> Content
    ) -> some View {
        if isSheetPresentation {
            VStack(alignment: .leading, spacing: 0) {
                content()
            }
            .padding(.horizontal, 14)
            .padding(.vertical, verticalPadding)
            .background(
                Color(uiColor: .secondarySystemGroupedBackground),
                in: RoundedRectangle(cornerRadius: 12, style: .continuous)
            )
        } else {
            content()
            if showsSidebarDividerAfter {
                Divider()
                    .opacity(0.45)
            }
        }
    }

    @ViewBuilder
    private var readOnlyMetadataSection: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(readOnlyMetadataFields) { field in
                let formatted = field.value.displayText(roster: roster)
                if typeSize.isAccessibilitySize {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(field.label)
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                        Text(formatted)
                            .font(.subheadline)
                            .foregroundStyle(Color(.label))
                            .textSelection(.enabled)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 2)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("metadata-\(field.key)")
                } else {
                    HStack(alignment: .center, spacing: 8) {
                        Text(field.label)
                            .font(.subheadline)
                            .foregroundStyle(HighContrastTint.secondaryText)
                            .lineLimit(1)
                            .frame(width: effectiveKeyColumnWidth, alignment: .leading)
                        Text(formatted)
                            .font(.subheadline)
                            .foregroundStyle(Color(.label))
                            .lineLimit(2)
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                    .accessibilityElement(children: .combine)
                    .accessibilityIdentifier("metadata-\(field.key)")
                }
            }
        }
    }

    @ViewBuilder
    private var templateVariablesRow: some View {
        let count = parsedDocument.templateVariables.count
        let summary = count == 0 ? "None" : (count == 1 ? "1 variable" : "\(count) variables")
        let keyLabel = Text("Variables")
            .font(.subheadline)
            .foregroundStyle(HighContrastTint.secondaryText)
            .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)

        let actionButton = Button {
            showsTemplateVariablesEditor = true
        } label: {
            Text(summary)
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
        }
        .accessibilityLabel("Template Variables, \(summary)")
        .accessibilityIdentifier("property-template-variables-button")

        inspectorPropertyRow(keyLabel, value: actionButton)
    }

    @ViewBuilder
    private var iconRow: some View {
        let keyLabel = Text("Icon")
            .font(.subheadline)
            .foregroundStyle(HighContrastTint.secondaryText)
            .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)

        let valueView = Group {
            if isReadOnly {
                iconPreviewLabel
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
            } else {
                Button {
                    showsIconEditor = true
                } label: {
                    HStack(spacing: 6) {
                        iconPreviewLabel
                        Spacer(minLength: 4)
                        Image(systemName: "chevron.up.chevron.down")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(HighContrastTint.secondaryText)
                    }
                    .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel(hasIcon ? "Change page icon" : "Add page icon")
                .accessibilityIdentifier("property-page-icon-button")
            }
        }

        inspectorPropertyRow(keyLabel, value: valueView)
    }

    @ViewBuilder
    private func inspectorPropertyRow<Key: View, Value: View>(_ key: Key, value: Value) -> some View {
        if typeSize.isAccessibilitySize {
            VStack(alignment: .leading, spacing: 2) {
                key
                value
            }
            .padding(.vertical, 2)
        } else {
            HStack(alignment: .center, spacing: 8) {
                key.frame(width: effectiveKeyColumnWidth, alignment: .leading)
                value
            }
            .frame(maxWidth: .infinity, minHeight: PropertyPanelMetrics.rowMinHeight, alignment: .leading)
        }
    }

    @ViewBuilder
    private var iconPreviewLabel: some View {
        if let pageIconImage {
            HStack(spacing: 6) {
                Image(uiImage: pageIconImage)
                    .resizable()
                    .scaledToFit()
                    .frame(width: 22, height: 22)
                Text("Custom")
                    .font(.subheadline)
                    .foregroundStyle(Color(.label))
            }
        } else if let iconText {
            Text(iconText)
                .font(.title3)
        } else {
            Text("Add icon…")
                .font(.subheadline)
                .foregroundStyle(HighContrastTint.secondaryText)
        }
    }
}
