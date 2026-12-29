package io.f7z.spiti.peer

import kotlinx.coroutines.NonCancellable
import kotlinx.coroutines.channels.awaitClose
import kotlinx.coroutines.flow.Flow
import kotlinx.coroutines.flow.callbackFlow
import kotlinx.coroutines.flow.conflate
import kotlinx.coroutines.isActive
import kotlinx.coroutines.withContext
import uniffi.notes_peer.FfiPluginException
import uniffi.notes_peer.RevisionObserver
import uniffi.notes_peer.StreamCloseReason
import uniffi.notes_peer.StreamSubscription
import java.util.concurrent.atomic.AtomicReference

/**
 * Bridges a UniFFI `StreamSubscription`-backed `subscribe_*` call into a conflating
 * Kotlin `Flow<ULong>` with deterministic cancellation and zero leaked Rust handles.
 */
fun notesPeerRevisionFlow(
    subscribe: suspend (RevisionObserver) -> StreamSubscription,
): Flow<ULong> = callbackFlow {
    val flowScope = this
    if (!flowScope.isActive) return@callbackFlow
    val handleRef = AtomicReference<StreamSubscription?>(null)
    val observer = object : RevisionObserver {
        override fun onRevision(revision: ULong) {
            trySend(revision)
        }

        override fun onClosed(reason: StreamCloseReason) {
            when (reason) {
                is StreamCloseReason.Ended -> close()
                is StreamCloseReason.NotFound -> close(FfiPluginException.NotFound(reason.detail))
                is StreamCloseReason.Failed -> close(FfiPluginException.ProviderFailure(reason.detail))
            }
        }
    }
    try {
        val handle = withContext(NonCancellable) {
            subscribe(observer)
        }
        handleRef.set(handle)
        if (!flowScope.isActive) return@callbackFlow
        awaitClose {
            handleRef.getAndSet(null)?.cancel()
        }
    } finally {
        handleRef.getAndSet(null)?.cancel()
    }
}.conflate()
