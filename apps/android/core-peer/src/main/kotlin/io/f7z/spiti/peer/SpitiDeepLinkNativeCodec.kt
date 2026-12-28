package io.f7z.spiti.peer

import io.f7z.spiti.domain.invites.ParsedSpitiLink
import io.f7z.spiti.domain.invites.SpitiDeepLinkCodec
import io.f7z.spiti.domain.invites.SpitiWorkspaceAddress
import io.f7z.spiti.domain.views.OpenDisposition
import io.f7z.spiti.domain.views.SplitPaneSize
import uniffi.notes_peer.FfiSpitiCapabilityLink
import uniffi.notes_peer.FfiSpitiNoteDeepLink
import uniffi.notes_peer.FfiSpitiUrl
import uniffi.notes_peer.FfiSpitiUrlParseResult
import uniffi.notes_peer.FfiWorkspaceAddress
import uniffi.notes_peer.extractSpitiCapabilityUrl
import uniffi.notes_peer.formatSpitiCapabilityHttpsUrl
import uniffi.notes_peer.formatSpitiUrl
import uniffi.notes_peer.formatWorkspaceAddressWireHost
import uniffi.notes_peer.groupIdForWorkspaceAddress
import uniffi.notes_peer.parseSpitiUrl
import uniffi.notes_peer.workspaceAddressForGroupId

/**
 * UniFFI adapter in `core-peer` implementing `core-domain`'s `SpitiDeepLinkCodec`
 * via the shared Rust `notes_peer::workspace_url` codec.
 */
object SpitiDeepLinkNativeCodec : SpitiDeepLinkCodec {
    private fun SpitiWorkspaceAddress.toFfi(): FfiWorkspaceAddress =
        when (this) {
            is SpitiWorkspaceAddress.DefaultLocal -> FfiWorkspaceAddress.DefaultLocal
            is SpitiWorkspaceAddress.Opaque -> FfiWorkspaceAddress.Opaque(host)
        }

    override fun workspaceAddressForGroupId(groupId: String?): SpitiWorkspaceAddress {
        val raw = groupId?.trim()?.takeIf { it.isNotEmpty() } ?: return SpitiWorkspaceAddress.DefaultLocal
        val host = workspaceAddressForGroupId(raw) ?: return SpitiWorkspaceAddress.DefaultLocal
        return SpitiWorkspaceAddress.Opaque(host)
    }

    override fun groupIdForWorkspaceAddress(address: SpitiWorkspaceAddress): String? =
        when (address) {
            is SpitiWorkspaceAddress.DefaultLocal -> null
            is SpitiWorkspaceAddress.Opaque -> groupIdForWorkspaceAddress(address.host)
        }

    override fun formatWorkspaceAddressWireHost(address: SpitiWorkspaceAddress): String =
        formatWorkspaceAddressWireHost(address.toFfi())

    override fun formatNoteUrl(
        workspaceAddress: SpitiWorkspaceAddress,
        path: String,
        itemId: String?,
        disposition: OpenDisposition?,
        splitSize: SplitPaneSize?,
    ): String? = formatSpitiUrl(
        FfiSpitiUrl.Note(
            link = FfiSpitiNoteDeepLink(
                workspaceAddress = workspaceAddress.toFfi(),
                path = path,
                itemId = itemId,
                disposition = disposition?.wireValue,
                splitSize = splitSize?.wireValue,
            )
        )
    )

    override fun formatInviteHttpsUrl(token: String): String? =
        formatSpitiCapabilityHttpsUrl(FfiSpitiCapabilityLink.GroupInvite(token))

    override fun formatInviteAppUrl(token: String): String? =
        formatSpitiUrl(FfiSpitiUrl.Capability(FfiSpitiCapabilityLink.GroupInvite(token)))

    override fun formatPairHttpsUrl(token: String): String? =
        formatSpitiCapabilityHttpsUrl(FfiSpitiCapabilityLink.DevicePairing(token))

    override fun formatPairAppUrl(token: String): String? =
        formatSpitiUrl(FfiSpitiUrl.Capability(FfiSpitiCapabilityLink.DevicePairing(token)))

    override fun extractCapabilityUrl(rawText: String): String? =
        extractSpitiCapabilityUrl(rawText)

    override fun parseSpitiUrl(rawUrl: String): ParsedSpitiLink? {
        val result = parseSpitiUrl(rawUrl)
        val parsed = (result as? FfiSpitiUrlParseResult.Valid)?.url ?: return null
        return when (parsed) {
            is FfiSpitiUrl.Note -> {
                val ffi = parsed.link
                val address = when (val addr = ffi.workspaceAddress) {
                    is FfiWorkspaceAddress.DefaultLocal -> SpitiWorkspaceAddress.DefaultLocal
                    is FfiWorkspaceAddress.Opaque -> SpitiWorkspaceAddress.Opaque(addr.host)
                }
                val explicitDisp = ffi.disposition?.let(OpenDisposition::fromWireValue)
                val size = ffi.splitSize?.let(SplitPaneSize::parse)
                val canonical = formatNoteUrl(address, ffi.path, ffi.itemId, explicitDisp, size) ?: return null
                ParsedSpitiLink.NoteDeepLink(
                    workspaceAddress = address,
                    path = ffi.path,
                    itemId = ffi.itemId,
                    disposition = explicitDisp ?: OpenDisposition.CURRENT_PANE,
                    splitSize = size,
                    canonicalUrl = canonical,
                )
            }
            is FfiSpitiUrl.Capability -> when (val cap = parsed.link) {
                is FfiSpitiCapabilityLink.GroupInvite -> {
                    val httpsUrl = formatInviteHttpsUrl(cap.token) ?: return null
                    val appUrl = formatInviteAppUrl(cap.token) ?: return null
                    ParsedSpitiLink.GroupInvite(cap.token, httpsUrl, appUrl)
                }
                is FfiSpitiCapabilityLink.DevicePairing -> {
                    val httpsUrl = formatPairHttpsUrl(cap.token) ?: return null
                    val appUrl = formatPairAppUrl(cap.token) ?: return null
                    ParsedSpitiLink.DevicePairing(cap.token, httpsUrl, appUrl)
                }
            }
            is FfiSpitiUrl.Folder -> null
        }
    }
}
