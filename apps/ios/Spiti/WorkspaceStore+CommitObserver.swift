import Foundation
import NotesPeer

extension WorkspaceStore {
    func recordObservedCommitSeq(_ seq: UInt64? = nil) {
        let observed = seq ?? notes.commitSeq()
        if observed > lastObservedCommitSeq {
            lastObservedCommitSeq = observed
        }
    }

    func startCommitObserver() {
        recordObservedCommitSeq()
        commitObserverTask?.cancel()
        guard !ProcessInfo.isBenchmarkIsolated else {
            commitObserverTask = nil
            return
        }
        let localNotes = notes
        commitObserverTask = Task { @MainActor [weak self] in
            let stream = notesPeerRevisionStream { observer in
                await localNotes.subscribeCommitRevisions(observer: observer)
            }
            do {
                for try await rev in stream {
                    guard !Task.isCancelled, let self else { break }
                    guard rev > self.lastObservedCommitSeq else { continue }
                    self.lastObservedCommitSeq = rev
                    MainThreadHitchWatchdog.shared.recordBreadcrumb(
                        category: "sync",
                        detail: "Applied commit rev \(rev)"
                    )
                    await self.reconcileFolderAsync(forceReload: true, notifyExternalEdit: false)
                }
            } catch {}
        }
    }
}
