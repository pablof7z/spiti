import Foundation
import SpitiCaptureKit
import SwiftUI
import UIKit

/// Interactive Share Extension (`com.apple.share-services`) for "Save to Spiti".
/// Reads `CaptureDirectorySnapshot` from the App Group and enqueues `.explicit(destination)`
/// into the shared spool without opening `NotesPeer` or SQLite out-of-process.
@objc(ShareExtensionViewController)
final class ShareExtensionViewController: UIViewController {
    private var hostingController: UIHostingController<ShareCaptureSheetView>?

    override func viewDidLoad() {
        super.viewDidLoad()
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let snapshot = (try? CaptureSpool.shared())?.readSnapshot()

        let rootView = ShareCaptureSheetView(
            extensionItems: items,
            snapshot: snapshot,
            onCancel: { [weak self] in
                self?.extensionContext?.cancelRequest(
                    withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError)
                )
            },
            onSave: { [weak self] draft, target in
                let spool = try CaptureSpool.shared()
                _ = try spool.enqueue(draft, target: target)
                let generator = UINotificationFeedbackGenerator()
                generator.notificationOccurred(.success)
                self?.extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
            }
        )

        let host = UIHostingController(rootView: rootView)
        addChild(host)
        host.view.translatesAutoresizingMaskIntoConstraints = false
        view.addSubview(host.view)
        NSLayoutConstraint.activate([
            host.view.topAnchor.constraint(equalTo: view.topAnchor),
            host.view.bottomAnchor.constraint(equalTo: view.bottomAnchor),
            host.view.leadingAnchor.constraint(equalTo: view.leadingAnchor),
            host.view.trailingAnchor.constraint(equalTo: view.trailingAnchor),
        ])
        host.didMove(toParent: self)
        hostingController = host
    }
}

private struct ShareCaptureSheetView: View {
    let extensionItems: [NSExtensionItem]
    let snapshot: CaptureDirectorySnapshot?
    let onCancel: () -> Void
    let onSave: (CaptureDraft, CaptureTarget) throws -> Void

    @State private var draft = CaptureDraft()
    @State private var isLoading = true
    @State private var selectedWorkspaceID: CaptureWorkspaceID?
    @State private var selectedFolderPath: String = "/"
    @State private var titleText: String = ""
    @State private var noteText: String = ""
    @State private var errorMessage: String?

    private var workspaces: [CaptureWorkspaceSummary] {
        snapshot?.workspaces ?? []
    }

    private var currentWorkspace: CaptureWorkspaceSummary? {
        workspaces.first { $0.id == selectedWorkspaceID } ?? workspaces.first
    }

    var body: some View {
        NavigationStack {
            Form {
                if isLoading {
                    Section {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text("Preparing shared item…")
                                .foregroundStyle(.secondary)
                        }
                    }
                } else {
                    Section("Destination") {
                        if workspaces.isEmpty {
                            Text("Open Spiti+ once to sync your workspaces. Saving will route to your active workspace.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                        } else {
                            Picker("Workspace", selection: Binding(
                                get: { selectedWorkspaceID ?? workspaces[0].id },
                                set: { newID in
                                    selectedWorkspaceID = newID
                                    if let summary = workspaces.first(where: { $0.id == newID }),
                                       !summary.logicalFolderPaths.contains(selectedFolderPath) {
                                        selectedFolderPath = "/"
                                    }
                                }
                            )) {
                                ForEach(workspaces) { workspace in
                                    Text(workspace.name).tag(workspace.id)
                                }
                            }

                            NavigationLink {
                                ShareFolderTreePickerView(
                                    folderPaths: currentWorkspace?.logicalFolderPaths ?? ["/"],
                                    selectedFolderPath: $selectedFolderPath
                                )
                            } label: {
                                HStack {
                                    Text("Folder")
                                    Spacer()
                                    Text(selectedFolderPath == "/" ? "Workspace Root (/)" : selectedFolderPath)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                        .truncationMode(.middle)
                                }
                            }
                        }
                    }

                    Section("Note") {
                        TextField("Title (optional)", text: $titleText)
                        TextField("Add a note…", text: $noteText, axis: .vertical)
                            .lineLimit(3...8)
                    }

                    if let web = draft.webContext {
                        Section("Webpage") {
                            VStack(alignment: .leading, spacing: 4) {
                                if let title = web.title, !title.isEmpty {
                                    Text(title)
                                        .font(.subheadline.weight(.medium))
                                }
                                Text(web.url.absoluteString)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(2)
                            }
                        }
                    }

                    if !draft.stagedAttachments.isEmpty {
                        Section("Attachments") {
                            ForEach(Array(draft.stagedAttachments.enumerated()), id: \.offset) { _, attachment in
                                Label(attachment.originalFilename, systemImage: "paperclip")
                                    .lineLimit(1)
                            }
                        }
                    }

                    if let errorMessage {
                        Section {
                            Text(errorMessage)
                                .font(.footnote)
                                .foregroundStyle(.red)
                        }
                    }
                }
            }
            .navigationTitle("Save to Spiti")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: onCancel)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        save()
                    }
                    .disabled(isLoading)
                }
            }
        }
        .task {
            let extracted = await CapturePayloadExtractor.extract(from: extensionItems)
            draft = extracted
            titleText = extracted.webContext?.title ?? ""
            noteText = extracted.noteText ?? ""
            if let hint = snapshot?.defaultQuickShare {
                selectedWorkspaceID = hint.workspaceID
                selectedFolderPath = hint.logicalFolderPath
            } else if let first = workspaces.first {
                selectedWorkspaceID = first.id
                selectedFolderPath = "/"
            }
            isLoading = false
        }
    }

    private func save() {
        var finalDraft = draft
        let trimmedTitle = titleText.trimmingCharacters(in: .whitespacesAndNewlines)
        finalDraft.titleOverride = trimmedTitle.isEmpty ? nil : trimmedTitle
        let trimmedNote = noteText.trimmingCharacters(in: .whitespacesAndNewlines)
        finalDraft.noteText = trimmedNote.isEmpty ? nil : trimmedNote

        let target: CaptureTarget
        if let workspaceID = selectedWorkspaceID ?? workspaces.first?.id {
            target = .explicit(CaptureDestination(
                workspaceID: workspaceID,
                logicalFolderPath: selectedFolderPath
            ))
        } else {
            target = .quickShareDefault
        }

        do {
            try onSave(finalDraft, target)
        } catch {
            errorMessage = error.localizedDescription
        }
    }
}

/// Hierarchical, searchable folder tree picker for `SpitiShareExtension` built on
/// `CaptureFolderTree` (matching Spiti's collapsible folder tree without importing `NotesPeer`).
private struct ShareFolderTreePickerView: View {
    let folderPaths: [String]
    @Binding var selectedFolderPath: String
    @Environment(\.dismiss) private var dismiss
    @State private var searchText = ""

    private var filteredNodes: [CaptureFolderTreeNode] {
        CaptureFolderTree.filtered(CaptureFolderTree.build(from: folderPaths), matching: searchText)
    }

    var body: some View {
        List {
            if searchText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                Button {
                    selectedFolderPath = "/"
                    dismiss()
                } label: {
                    HStack {
                        Label("Workspace Root (/)", systemImage: "house")
                            .foregroundStyle(.primary)
                        Spacer()
                        if selectedFolderPath == "/" {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                        }
                    }
                }
            }

            OutlineGroup(filteredNodes, children: \.children) { node in
                Button {
                    selectedFolderPath = node.logicalPath
                    dismiss()
                } label: {
                    HStack {
                        Label(node.name, systemImage: "folder")
                            .foregroundStyle(.primary)
                        Spacer()
                        if selectedFolderPath.caseInsensitiveCompare(node.logicalPath) == .orderedSame {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.tint)
                        }
                    }
                }
            }
        }
        .searchable(text: $searchText, prompt: "Search folders")
        .navigationTitle("Choose Folder")
        .navigationBarTitleDisplayMode(.inline)
    }
}
