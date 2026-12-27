import Combine
import SpitiPluginKit
import SwiftUI

struct CreationDirectoryTarget: Identifiable {
    let id = UUID()
    let directory: String
    var initialTitle: String = ""
    var disposition: OpenDisposition? = nil
    var sourcePaneID: UUID? = nil
    var onComplete: (@MainActor (CreatedNoteResult?) -> Void)? = nil
}

struct PendingTemplateLaunch: Identifiable {
    let id = UUID()
    let request: TemplateLaunchRequest
    let disposition: OpenDisposition
    let sourcePaneID: UUID?
}

struct LayoutEditorPresentation: Identifiable {
    let id = UUID()
    let existingLayout: WorkspaceLayoutDefinition?
    let initialRootPath: String?
    var onComplete: (@MainActor (WorkspaceLayoutDefinition?) -> Void)? = nil
}

struct WorkspaceCreationSheetsModifier: ViewModifier {
    let store: WorkspaceStore
    let activeNewNoteDirectory: String
    @Binding var newContactTarget: CreationDirectoryTarget?
    @Binding var pendingContactPickerDirectory: String?
    @Binding var pendingContactPickerCompletion: (@MainActor (CreatedNoteResult?) -> Void)?
    @Binding var pendingContactPickerDisposition: OpenDisposition?
    @Binding var pendingContactPickerSourcePaneID: UUID?
    @Binding var showingWorkspaceContactPicker: Bool
    @Binding var newViewTarget: CreationDirectoryTarget?
    @Binding var newViewErrorMessage: String?
    @Binding var pendingTemplateLaunch: PendingTemplateLaunch?
    let onFinishTemplateLaunch: (PendingTemplateLaunch, [String: String]) -> Void
    let onOpenEntry: (String, OpenDisposition?, UUID?) -> NavigationPlacement
    @Environment(\.activeWorkspaceLayoutID) private var activeWorkspaceLayoutID
    @State private var lastContactTarget: CreationDirectoryTarget? = nil
    @State private var lastViewTarget: CreationDirectoryTarget? = nil

    func body(content: Content) -> some View {
        content
            .onChange(of: newContactTarget?.id) { _, _ in
                if let target = newContactTarget { lastContactTarget = target }
            }
            .onChange(of: newViewTarget?.id) { _, _ in
                if let target = newViewTarget { lastViewTarget = target }
            }
            .sheet(item: $newContactTarget, onDismiss: {
                if pendingContactPickerDirectory != nil {
                    showingWorkspaceContactPicker = true
                } else if let pending = lastContactTarget {
                    lastContactTarget = nil
                    pending.onComplete?(nil)
                }
            }) { target in
                NewContactSheet(
                    initialName: target.initialTitle,
                    onImportFromContacts: {
                        pendingContactPickerDirectory = target.directory
                        pendingContactPickerDisposition = target.disposition
                        pendingContactPickerSourcePaneID = target.sourcePaneID
                        pendingContactPickerCompletion = target.onComplete
                        lastContactTarget = nil
                    },
                    onCreate: { name, phone, email, role, notes in
                        let createdPath = store.createContact(
                            name: name,
                            phone: phone,
                            email: email,
                            role: role,
                            notes: notes,
                            inDirectory: target.directory
                        )
                        let placement = onOpenEntry(createdPath, target.disposition, target.sourcePaneID)
                        lastContactTarget = nil
                        target.onComplete?(CreatedNoteResult(storagePath: createdPath, placement: placement))
                    }
                )
            }
            .background(
                ContactPickerPresenter(
                    isPresented: $showingWorkspaceContactPicker,
                    onSelect: { imported in
                        let directory = pendingContactPickerDirectory ?? activeNewNoteDirectory
                        let disposition = pendingContactPickerDisposition
                        let sourcePaneID = pendingContactPickerSourcePaneID
                        let completion = pendingContactPickerCompletion
                        pendingContactPickerDirectory = nil
                        pendingContactPickerDisposition = nil
                        pendingContactPickerSourcePaneID = nil
                        pendingContactPickerCompletion = nil
                        let createdPath = store.createContact(
                            name: imported.name,
                            phone: imported.phone,
                            email: imported.email,
                            role: imported.role,
                            address: imported.address,
                            notes: imported.notes,
                            inDirectory: directory
                        )
                        let placement = onOpenEntry(createdPath, disposition, sourcePaneID)
                        completion?(CreatedNoteResult(storagePath: createdPath, placement: placement))
                    },
                    onCancel: {
                        let completion = pendingContactPickerCompletion
                        pendingContactPickerDirectory = nil
                        pendingContactPickerDisposition = nil
                        pendingContactPickerSourcePaneID = nil
                        pendingContactPickerCompletion = nil
                        completion?(nil)
                    }
                )
            )
            .sheet(item: $newViewTarget, onDismiss: {
                if let pending = lastViewTarget {
                    lastViewTarget = nil
                    pending.onComplete?(nil)
                }
            }) { target in
                NewViewSheet(directory: target.directory, initialTitle: target.initialTitle) { view, pinToSidebar in
                    do {
                        let createdPath = try store.createViewNote(
                            view,
                            folder: target.directory,
                            pinForMe: pinToSidebar,
                            pinLayoutID: activeWorkspaceLayoutID
                        )
                        let placement = onOpenEntry(createdPath, target.disposition, target.sourcePaneID)
                        lastViewTarget = nil
                        target.onComplete?(CreatedNoteResult(storagePath: createdPath, placement: placement))
                    } catch {
                        newViewErrorMessage = error.localizedDescription
                        lastViewTarget = nil
                        target.onComplete?(nil)
                    }
                }
            }
            .onChange(of: store.settingsGroupKey) { _, _ in
                pendingTemplateLaunch = nil
            }
            .sheet(item: $pendingTemplateLaunch) { launch in
                TemplateVariablesPromptSheet(
                    title: launch.request.displayName,
                    variables: launch.request.variables,
                    initialValues: store.defaultVariableValues(for: launch.request),
                    onCancel: {
                        pendingTemplateLaunch = nil
                    },
                    onSubmit: { values in
                        guard pendingTemplateLaunch?.id == launch.id else { return }
                        pendingTemplateLaunch = nil
                        onFinishTemplateLaunch(launch, values)
                    }
                )
            }
            .alert(
                "Couldn’t Create View",
                isPresented: Binding(
                    get: { newViewErrorMessage != nil },
                    set: { if !$0 { newViewErrorMessage = nil } }
                )
            ) {
                Button("OK", role: .cancel) {}
            } message: {
                Text(newViewErrorMessage ?? "Please try again.")
            }
    }
}

enum WorkspaceDestination: Hashable {
    case file(path: String, autoFocus: Bool, pendingSubNote: PendingSubNote? = nil)
    case newDraft(NewNoteDraft)
    case search
    case web(id: UUID, url: String)
}

struct PendingSubNote: Hashable {
    let parentPath: String
    let block: MarkdownBlock

    var title: String {
        block.displayText.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    var initialBody: String { "# \(title)\n" }
}

private struct WorkspacePullDownQuickOpenKey: EnvironmentKey {
    static let defaultValue: (() -> Void)? = nil
}

extension EnvironmentValues {
    var workspacePullDownQuickOpen: (() -> Void)? {
        get { self[WorkspacePullDownQuickOpenKey.self] }
        set { self[WorkspacePullDownQuickOpenKey.self] = newValue }
    }
}

struct PullDownQuickOpenModifier: ViewModifier {
    let isEnabled: Bool
    @Environment(\.workspacePullDownQuickOpen) private var onPullDownQuickOpen
    @State private var overscroll: CGFloat = 0
    @State private var didTrigger = false

    private let cueStartOffset: CGFloat = 24
    private let triggerThreshold: CGFloat = 136

    private var progress: CGFloat {
        guard isEnabled, onPullDownQuickOpen != nil else { return 0 }
        let span = max(1, triggerThreshold - cueStartOffset)
        return min(1, max(0, (overscroll - cueStartOffset) / span))
    }

    func body(content: Content) -> some View {
        #if targetEnvironment(macCatalyst)
        content
        #else
        content
            .onScrollGeometryChange(for: CGFloat.self) { geo in
                max(0, -(geo.contentOffset.y + geo.contentInsets.top))
            } action: { _, nextOverscroll in
                overscroll = nextOverscroll
                guard isEnabled, let onPullDownQuickOpen else {
                    if nextOverscroll < 8 { didTrigger = false }
                    return
                }
                if nextOverscroll >= triggerThreshold && !didTrigger {
                    didTrigger = true
                    UIImpactFeedbackGenerator(style: .medium).impactOccurred()
                    onPullDownQuickOpen()
                } else if nextOverscroll < 12 {
                    didTrigger = false
                }
            }
            .overlay(alignment: .top) {
                if progress > 0.02 {
                    let armed = progress >= 1 || didTrigger
                    HStack(spacing: 8) {
                        ZStack {
                            Circle()
                                .stroke(Color(.tertiaryLabel).opacity(0.35), lineWidth: 2)
                                .frame(width: 24, height: 24)
                            Circle()
                                .trim(from: 0, to: progress)
                                .stroke(
                                    armed ? Color(.label) : Color(.secondaryLabel),
                                    style: StrokeStyle(lineWidth: 2, lineCap: .round)
                                )
                                .rotationEffect(.degrees(-90))
                                .frame(width: 24, height: 24)
                            Image(systemName: "arrow.up.right.square")
                                .font(.system(size: 11, weight: .semibold))
                                .foregroundStyle(armed ? Color(.label) : Color(.secondaryLabel))
                        }
                        Text(armed ? "Launcher" : "Pull for Launcher")
                            .font(.caption.weight(.medium))
                            .foregroundStyle(armed ? Color(.label) : Color(.secondaryLabel))
                    }
                    .scaleEffect(0.86 + 0.14 * progress)
                    .opacity(min(1, progress * 1.4))
                    .padding(.top, min(28, max(8, (overscroll - cueStartOffset) * 0.28)))
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
                }
            }
        #endif
    }
}

enum DocumentBlockKind {
    case inlineView
    case kanbanColumn
}

@MainActor
final class DocumentBlockRequest {
    let kind: DocumentBlockKind
    var accepted = false

    init(_ kind: DocumentBlockKind) {
        self.kind = kind
    }
}

struct CanInsertDocumentBlock: PreferenceKey {
    static let defaultValue = false

    static func reduce(value: inout Bool, nextValue: () -> Bool) {
        value = nextValue() || value
    }
}

extension EnvironmentValues {
    @Entry var documentBlockRequests: PassthroughSubject<DocumentBlockRequest, Never>? = nil
}

extension Notification.Name {
    static let spitiToggleSidebar = Notification.Name("app.pfer.spiti.toggleSidebar")
    static let spitiToggleProperties = Notification.Name("app.pfer.spiti.toggleProperties")
    static let spitiSaveActiveNote = Notification.Name("app.pfer.spiti.saveActiveNote")
}
