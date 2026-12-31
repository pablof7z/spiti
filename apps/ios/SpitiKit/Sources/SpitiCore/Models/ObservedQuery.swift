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
public final class ObservedQuery<Value: Equatable & Sendable> {
    private(set) var value: Value

    @ObservationIgnored private let notes: LocalNotes
    @ObservationIgnored private let query: @Sendable (LocalNotes) -> Value
    @ObservationIgnored private var observationTask: Task<Void, Never>?
    @ObservationIgnored private var generation: UInt64 = 0

    public init(
        notes: LocalNotes,
        query: @escaping @Sendable (LocalNotes) -> Value
    ) {
        self.notes = notes
        self.query = query
        let initialSeq = notes.commitSeq()
        self.value = query(notes)
        self.observationTask = Task { @MainActor [weak self, notes, query] in
            guard !Task.isCancelled else { return }
            let stream = notesPeerRevisionStream { observer in
                let subscription = await notes.subscribeCommitRevisions(observer: observer)
                let attachedSeq = notes.commitSeq()
                if attachedSeq > initialSeq {
                    observer.onRevision(revision: attachedSeq)
                }
                return subscription
            }
            do {
                for try await _ in stream {
                    guard !Task.isCancelled, let startGen = self?.generation else { break }
                    let next = await Task.detached(priority: .userInitiated) {
                        query(notes)
                    }.value
                    guard !Task.isCancelled, let self else { break }
                    guard self.generation == startGen else { continue }
                    if next != self.value {
                        self.value = next
                    }
                }
            } catch {}
        }
    }

    public func refresh() {
        generation &+= 1
        let next = query(notes)
        if next != value {
            value = next
        }
    }

    deinit {
        observationTask?.cancel()
    }
}
