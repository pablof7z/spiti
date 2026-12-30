import Foundation
import NotesPeer

/// Serializes blocking `LocalNotes.applyNoteEdit` calls off `@MainActor` in strict FIFO order
/// per storage path. When multiple edits arrive for the same path while an earlier write is in
/// flight, intermediate edits coalesce onto the latest markdown and rebase onto the `saved`
/// snapshot returned by the preceding write.
actor NoteWriteActor {
    typealias ApplyEdit = @Sendable (LocalNotes, String, PeerNoteEditSnapshot, String) throws -> PeerNoteEditResult

    private struct PendingWrite {
        var snapshot: PeerNoteEditSnapshot
        var markdown: String
        var notes: LocalNotes
        var waiters: [CheckedContinuation<PeerNoteEditResult, Error>]
    }

    private struct PathQueue {
        var isRunning: Bool = false
        var pending: PendingWrite?
        var drainWaiters: [CheckedContinuation<Void, Never>] = []
    }

    private let applyEdit: ApplyEdit
    private var queues: [String: PathQueue] = [:]
    private var supersededBases: [String: [ObjectIdentifier: PeerNoteEditSnapshot]] = [:]

    init(
        applyEdit: @escaping ApplyEdit = { notes, path, snapshot, markdown in
            try notes.applyNoteEdit(path: path, snapshot: snapshot, markdown: markdown)
        }
    ) {
        self.applyEdit = applyEdit
    }

    func enqueue(
        path: String,
        snapshot: PeerNoteEditSnapshot,
        markdown: String,
        notes: LocalNotes
    ) async throws -> PeerNoteEditResult {
        try await withCheckedThrowingContinuation { continuation in
            var queue = queues[path] ?? PathQueue()
            if var pending = queue.pending {
                pending.markdown = markdown
                pending.notes = notes
                pending.waiters.append(continuation)
                queue.pending = pending
            } else {
                queue.pending = PendingWrite(
                    snapshot: snapshot,
                    markdown: markdown,
                    notes: notes,
                    waiters: [continuation]
                )
            }
            let shouldStart = !queue.isRunning
            if shouldStart {
                queue.isRunning = true
            }
            queues[path] = queue
            if shouldStart {
                Task {
                    await self.drain(path: path)
                }
            }
        }
    }

    func flush(path: String? = nil) async {
        if let path {
            while queues[path]?.isRunning == true {
                await withCheckedContinuation { continuation in
                    guard var queue = queues[path], queue.isRunning else {
                        continuation.resume()
                        return
                    }
                    queue.drainWaiters.append(continuation)
                    queues[path] = queue
                }
            }
            return
        }
        while let runningPath = queues.first(where: { $0.value.isRunning })?.key {
            await flush(path: runningPath)
        }
    }

    private func drain(path: String) async {
        var chainedBase: PeerNoteEditSnapshot?
        let applyEdit = self.applyEdit
        while true {
            guard var queue = queues[path], let work = queue.pending else {
                finishDrain(path: path)
                return
            }
            queue.pending = nil
            queues[path] = queue

            let baseSnapshot = resolveBaseSnapshot(
                for: path,
                requested: work.snapshot,
                chainedBase: chainedBase
            )
            let requestedBaseID = ObjectIdentifier(work.snapshot.base)
            let effectiveBaseID = ObjectIdentifier(baseSnapshot.base)

            let result: Result<PeerNoteEditResult, Error> = await Task.detached(priority: .userInitiated) {
                Result {
                    try applyEdit(work.notes, path, baseSnapshot, work.markdown)
                }
            }.value

            switch result {
            case .success(let editResult):
                let saved = editResult.snapshot
                chainedBase = saved
                var transitions = supersededBases[path] ?? [:]
                transitions[requestedBaseID] = saved
                transitions[effectiveBaseID] = saved
                supersededBases[path] = transitions
                for waiter in work.waiters {
                    waiter.resume(returning: editResult)
                }
            case .failure(let error):
                for waiter in work.waiters {
                    waiter.resume(throwing: error)
                }
            }
        }
    }

    private func resolveBaseSnapshot(
        for path: String,
        requested: PeerNoteEditSnapshot,
        chainedBase: PeerNoteEditSnapshot?
    ) -> PeerNoteEditSnapshot {
        if let chainedBase {
            return chainedBase
        }
        let requestedID = ObjectIdentifier(requested.base)
        if let advanced = supersededBases[path]?[requestedID] {
            return advanced
        }
        supersededBases.removeValue(forKey: path)
        return requested
    }

    private func finishDrain(path: String) {
        guard var queue = queues[path] else { return }
        if queue.pending != nil {
            Task { await self.drain(path: path) }
            return
        }
        let waiters = queue.drainWaiters
        queue.isRunning = false
        queue.drainWaiters = []
        queues.removeValue(forKey: path)
        for waiter in waiters {
            waiter.resume()
        }
    }
}

extension WorkspaceStore {
    struct InFlightAsyncEdit {
        let generation: UInt64
        let markdown: String
        let editorBase: PeerNoteEditSnapshot
    }

    @discardableResult
    func applyEditorEditAsync(
        _ rawPath: String,
        from snapshot: PeerNoteEditSnapshot,
        markdown newText: String
    ) -> Task<Void, Never> {
        guard let path = notePath(rawPath) else { return Task {} }
        do {
            try beforeSave?(newText)
        } catch {
            didFail(error, path: path, draft: newText, editorBase: snapshot)
            return Task {}
        }

        asyncEditGeneration &+= 1
        let generation = asyncEditGeneration
        inFlightAsyncEdits[path] = InFlightAsyncEdit(
            generation: generation,
            markdown: newText,
            editorBase: snapshot
        )

        let writeActor = noteWriteActor
        let localNotes = notes
        let task = Task { @MainActor [weak self] in
            do {
                let result = try await writeActor.enqueue(
                    path: path,
                    snapshot: snapshot,
                    markdown: newText,
                    notes: localNotes
                )
                guard let self else { return }
                self.recordObservedCommitSeq()
                guard let inFlight = self.inFlightAsyncEdits[path],
                      inFlight.generation == generation else {
                    return
                }
                self.inFlightAsyncEdits.removeValue(forKey: path)
                self.inFlightAsyncWriteTasks.removeValue(forKey: path)
                let saved = result.snapshot
                self.folderWatcher?.recordLocalWrite(
                    relativePath: path,
                    expectedByteCount: saved.markdown.utf8.count
                )
                self.didWrite(
                    self.recordAndMergeBacklinks(
                        primary: [path: saved.markdown],
                        backlinks: result.updatedBacklinks
                    )
                )
                self.editorSnapshots[path] = saved
            } catch {
                guard let self,
                      let inFlight = self.inFlightAsyncEdits[path],
                      inFlight.generation == generation else {
                    return
                }
                self.inFlightAsyncEdits.removeValue(forKey: path)
                self.inFlightAsyncWriteTasks.removeValue(forKey: path)
                self.didFail(error, path: path, draft: newText, editorBase: snapshot)
            }
        }
        inFlightAsyncWriteTasks[path] = task
        return task
    }

    func flushNoteWrites(path rawPath: String? = nil) async {
        if let rawPath {
            let resolved = notePath(rawPath) ?? rawPath
            await noteWriteActor.flush(path: resolved)
            if let task = inFlightAsyncWriteTasks[resolved] {
                await task.value
            }
            return
        }
        await noteWriteActor.flush(path: nil)
        let pendingTasks = Array(inFlightAsyncWriteTasks.values)
        for task in pendingTasks {
            await task.value
        }
    }
}
