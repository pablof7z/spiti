import SwiftUI

struct ReviewView: View {
    @ObservedObject var store: NoteStore
    let noteID: UUID
    @Environment(\.dismiss) private var dismiss
    @State private var message: String?

    var body: some View {
        NavigationStack {
            List {
                ForEach(store.note(noteID)?.reviews ?? []) { review in
                    Section("Shared version") { version(review.headText) }
                    Section("Other edit") { version(review.submittedText) }
                    Section {
                        Button("Mark reviewed") {
                            do {
                                if try store.queueResolution(review, on: noteID) {
                                    dismiss()
                                } else {
                                    message = "Wait for pending edits to sync, then try again."
                                }
                            } catch {
                                message = "Couldn't save the review action. Try again."
                            }
                        }
                        if let message { Text(message).foregroundStyle(.secondary) }
                    }
                }
            }
            .navigationTitle("Review edits")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { Button("Done") { dismiss() } }
        }
    }

    private func version(_ text: String) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(text.isEmpty ? "Empty note" : text).textSelection(.enabled)
            Button("Copy") { UIPasteboard.general.string = text }
        }
    }
}
