import Combine
import SwiftUI

struct CreationDirectoryTarget: Identifiable, Hashable {
    let id = UUID()
    let directory: String
    var initialTitle: String = ""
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
}

struct WorkspaceCreationSheetsModifier: ViewModifier {
    let store: WorkspaceStore
    let activeNewNoteDirectory: String
    @Binding var newContactTarget: CreationDirectoryTarget?
    @Binding var pendingContactPickerDirectory: String?
    @Binding var showingWorkspaceContactPicker: Bool
    @Binding var newViewTarget: CreationDirectoryTarget?
    @Binding var newViewErrorMessage: String?
    @Binding var pendingTemplateLaunch: PendingTemplateLaunch?
    let onFinishTemplateLaunch: (PendingTemplateLaunch, [String: String]) -> Void
    let onOpenEntry: (String) -> Void
    @Environment(\.activeWorkspaceLayoutID) private var activeWorkspaceLayoutID

    func body(content: Content) -> some View {
        content
            .sheet(item: $newContactTarget, onDismiss: {
                if pendingContactPickerDirectory != nil {
                    showingWorkspaceContactPicker = true
                }
            }) { target in
                NewContactSheet(
                    initialName: target.initialTitle,
                    onImportFromContacts: {
                        pendingContactPickerDirectory = target.directory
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
                        onOpenEntry(createdPath)
                    }
                )
            }
            .background(
                ContactPickerPresenter(isPresented: $showingWorkspaceContactPicker) { imported in
                    let directory = pendingContactPickerDirectory ?? activeNewNoteDirectory
                    pendingContactPickerDirectory = nil
                    let createdPath = store.createContact(
                        name: imported.name,
                        phone: imported.phone,
                        email: imported.email,
                        role: imported.role,
                        address: imported.address,
                        notes: imported.notes,
                        inDirectory: directory
                    )
                    onOpenEntry(createdPath)
                }
            )
            .sheet(item: $newViewTarget) { target in
                NewViewSheet(directory: target.directory, initialTitle: target.initialTitle) { view, pinToSidebar in
                    do {
                        let createdPath = try store.createViewNote(
                            view,
                            folder: target.directory,
                            pinForMe: pinToSidebar,
                            pinLayoutID: activeWorkspaceLayoutID
                        )
                        onOpenEntry(createdPath)
                    } catch {
                        newViewErrorMessage = error.localizedDescription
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
