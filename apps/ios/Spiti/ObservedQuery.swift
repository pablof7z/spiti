import Foundation
import NotesPeer
import Observation

/// Live, `@Observable` projection over `LocalNotes` driven by Rust's
/// `subscribeCommitRevisions` stream.
///
/// Computes its initial value synchronously on `init` to avoid first-render flicker,
/// re-evaluates `query` off `@MainActor` on each external commit revision, and
/// deduplicates updates via `Equatable` so unrelated commits do not invalidate SwiftUI views.
@MainActor
@Observable
final class ObservedQuery<Value: Equatable & Sendable> {
    private(set) var value: Value

    @ObservationIgnored private let notes: LocalNotes
    @ObservationIgnored private let query: @Sendable (LocalNotes) -> Value
    @ObservationIgnored private var observationTask: Task<Void, Never>?

    init(
        notes: LocalNotes,
        query: @escaping @Sendable (LocalNotes) -> Value
    ) {
        self.notes = notes
        self.query = query
        self.value = query(notes)
        self.observationTask = Task { @MainActor [weak self, notes, query] in
            let stream = notesPeerRevisionStream { observer in
                await notes.subscribeCommitRevisions(observer: observer)
            }
            do {
                for try await _ in stream {
                    guard !Task.isCancelled, self != nil else { break }
                    let next = await Task.detached(priority: .userInitiated) {
                        query(notes)
                    }.value
                    guard !Task.isCancelled, let self else { break }
                    if next != self.value {
                        self.value = next
                    }
                }
            } catch {}
        }
    }

    func refresh() {
        let next = query(notes)
        if next != value {
            value = next
        }
    }

    deinit {
        observationTask?.cancel()
    }
}
