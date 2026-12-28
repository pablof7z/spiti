package io.f7z.spiti.peer

import io.f7z.spiti.domain.invites.ParsedSpitiLink
import io.f7z.spiti.domain.invites.SpitiDeepLinkCodec
import io.f7z.spiti.domain.invites.SpitiWorkspaceAddress
import io.f7z.spiti.domain.views.OpenDisposition
import io.f7z.spiti.domain.views.SplitPaneSize
import uniffi.notes_peer.FfiSpitiNoteDeepLink
import uniffi.notes_peer.FfiWorkspaceAddress
import uniffi.notes_peer.formatSpitiNoteUrl
import uniffi.notes_peer.groupIdForWorkspaceAddress
import uniffi.notes_peer.parseSpitiNoteUrl
import uniffi.notes_peer.workspaceAddressForGroupId

/**
 * UniFFI adapter in `core-peer` implementing `core-domain`'s `SpitiDeepLinkCodec`
 * via the shared Rust `notes_peer::workspace_url` codec.
 */
object SpitiDeepLinkNativeCodec : SpitiDeepLinkCodec {
    override fun workspaceAddressForGroupId(groupId: String?): SpitiWorkspaceAddress {
        val raw = groupId?.trim()?.takeIf { it.isNotEmpty() } ?: return SpitiWorkspaceAddress.DefaultLocal
        val host = workspaceAddressForGroupId(raw) ?: return SpitiWorkspaceAddress.DefaultLocal
        return SpitiWorkspaceAddress.Opaque(host)
    }

    override fun groupIdForWorkspaceAddress(address: SpitiWorkspaceAddress): String? =
        when (address) {
            is SpitiWorkspaceAddress.DefaultLocal -> null
            is SpitiWorkspaceAddress.Opaque -> groupIdForWorkspaceAddress(address.wireHost)
        }

    override fun formatNoteUrl(
        workspaceAddress: SpitiWorkspaceAddress,
        path: String,
        itemId: String?,
        disposition: OpenDisposition?,
        splitSize: SplitPaneSize?,
    ): String? {
        val ffiAddress = when (workspaceAddress) {
            is SpitiWorkspaceAddress.DefaultLocal -> FfiWorkspaceAddress.DefaultLocal
            is SpitiWorkspaceAddress.Opaque -> FfiWorkspaceAddress.Opaque(workspaceAddress.wireHost)
        }
        return formatSpitiNoteUrl(
            FfiSpitiNoteDeepLink(
                workspaceAddress = ffiAddress,
                path = path,
                itemId = itemId,
                disposition = disposition?.wireValue,
                splitSize = splitSize?.wireValue,
            )
        )
    }

    override fun parseNoteUrl(rawUrl: String): ParsedSpitiLink.NoteDeepLink? {
        val ffi = parseSpitiNoteUrl(rawUrl) ?: return null
        val address = when (val addr = ffi.workspaceAddress) {
            is FfiWorkspaceAddress.DefaultLocal -> SpitiWorkspaceAddress.DefaultLocal
            is FfiWorkspaceAddress.Opaque -> SpitiWorkspaceAddress.Opaque(addr.host)
        }
        val groupId = groupIdForWorkspaceAddress(address)
        val explicitDisp = ffi.disposition?.let(OpenDisposition::fromWireValue)
        val size = ffi.splitSize?.let(SplitPaneSize::parse)
        val canonical = formatNoteUrl(address, ffi.path, ffi.itemId, explicitDisp, size) ?: rawUrl
        return ParsedSpitiLink.NoteDeepLink(
            workspaceAddress = address,
            groupId = groupId,
            path = ffi.path,
            itemId = ffi.itemId,
            disposition = explicitDisp ?: OpenDisposition.CURRENT_PANE,
            splitSize = size,
            canonicalUrl = canonical,
        )
    }
}
