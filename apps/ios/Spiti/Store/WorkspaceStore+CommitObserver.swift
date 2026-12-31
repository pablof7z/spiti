import Foundation
import SpitiDesignSystem
import NotesPeer
import SpitiCore

extension WorkspaceStore {
    func startCommitObserver() {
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
                for try await _ in stream {
                    guard !Task.isCancelled, let self else { break }
                    await self.reconcileFolderAsync(forceReload: true, notifyExternalEdit: false)
                }
            } catch {}
        }
    }
}
