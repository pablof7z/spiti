package io.f7z.spiti.peer

import io.f7z.spiti.domain.invites.ParsedSpitiLink
import io.f7z.spiti.domain.invites.SpitiDeepLinkCodec
import io.f7z.spiti.domain.invites.SpitiWorkspaceAddress
import io.f7z.spiti.domain.views.Disposition
import uniffi.notes_peer.FfiSpitiCapabilityLink
import uniffi.notes_peer.FfiSpitiNoteDeepLink
import uniffi.notes_peer.FfiSpitiUrl
import uniffi.notes_peer.FfiSpitiUrlParseResult
import uniffi.notes_peer.FfiWorkspaceAddress
import uniffi.notes_peer.extractSpitiCapabilityUrl
import uniffi.notes_peer.formatSpitiCapabilityHttpsUrl
import uniffi.notes_peer.formatSpitiUrl
import uniffi.notes_peer.formatWorkspaceAddressWireHost
import uniffi.notes_peer.parseSpitiUrl as parseNativeSpitiUrl
import uniffi.notes_peer.workspaceSlugForName

/**
 * UniFFI adapter in `core-peer` implementing `core-domain`'s `SpitiDeepLinkCodec`
 * via the shared Rust `notes_peer::workspace_url` codec.
 */
object SpitiDeepLinkNativeCodec : SpitiDeepLinkCodec {
    private fun SpitiWorkspaceAddress.toFfi(): FfiWorkspaceAddress =
        when (this) {
            is SpitiWorkspaceAddress.DefaultLocal -> FfiWorkspaceAddress.DefaultLocal
            is SpitiWorkspaceAddress.Slug -> FfiWorkspaceAddress.Slug(slug)
        }

    override fun workspaceAddressForName(workspaceName: String?): SpitiWorkspaceAddress {
        val raw = workspaceName?.trim()?.takeIf { it.isNotEmpty() } ?: return SpitiWorkspaceAddress.DefaultLocal
        val slug = workspaceSlugForName(raw) ?: return SpitiWorkspaceAddress.DefaultLocal
        return SpitiWorkspaceAddress.Slug(slug)
    }

    override fun formatWorkspaceAddressWireHost(address: SpitiWorkspaceAddress): String =
        formatWorkspaceAddressWireHost(address.toFfi())

    override fun formatNoteUrl(
        workspaceAddress: SpitiWorkspaceAddress,
        path: String,
        itemId: String?,
        disposition: Disposition?,
    ): String? = formatSpitiUrl(
        FfiSpitiUrl.Note(
            link = FfiSpitiNoteDeepLink(
                workspaceAddress = workspaceAddress.toFfi(),
                path = path,
                itemId = itemId,
                disposition = disposition?.wireValue,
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
        val result = parseNativeSpitiUrl(rawUrl)
        val parsed = (result as? FfiSpitiUrlParseResult.Valid)?.url ?: return null
        return when (parsed) {
            is FfiSpitiUrl.Note -> {
                val ffi = parsed.link
                val address = when (val addr = ffi.workspaceAddress) {
                    is FfiWorkspaceAddress.DefaultLocal -> SpitiWorkspaceAddress.DefaultLocal
                    is FfiWorkspaceAddress.Slug -> SpitiWorkspaceAddress.Slug(addr.slug)
                }
                val explicitDisp = ffi.disposition?.let(Disposition::parseWire)
                val canonical = formatNoteUrl(address, ffi.path, ffi.itemId, explicitDisp) ?: return null
                ParsedSpitiLink.NoteDeepLink(
                    workspaceAddress = address,
                    path = ffi.path,
                    itemId = ffi.itemId,
                    disposition = explicitDisp ?: Disposition.CurrentPane,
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
