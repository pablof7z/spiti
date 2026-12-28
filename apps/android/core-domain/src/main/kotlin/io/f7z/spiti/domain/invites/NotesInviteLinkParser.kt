package io.f7z.spiti.domain.invites

import io.f7z.spiti.domain.views.OpenDisposition
import io.f7z.spiti.domain.views.SplitPaneSize

sealed class SpitiWorkspaceAddress {
    data object DefaultLocal : SpitiWorkspaceAddress()
    data class Opaque(val host: String) : SpitiWorkspaceAddress()
}

/**
 * Pure domain codec boundary for canonical `spiti://` and `https://notes.f7z.io/` URLs.
 * Implemented in `core-peer` by `SpitiDeepLinkNativeCodec` (UniFFI -> `notes_peer::workspace_url`).
 */
interface SpitiDeepLinkCodec {
    fun workspaceAddressForGroupId(groupId: String?): SpitiWorkspaceAddress
    fun groupIdForWorkspaceAddress(address: SpitiWorkspaceAddress): String?
    fun formatWorkspaceAddressWireHost(address: SpitiWorkspaceAddress): String
    fun parseSpitiUrl(rawUrl: String): ParsedSpitiLink?
    fun formatNoteUrl(
        workspaceAddress: SpitiWorkspaceAddress,
        path: String,
        itemId: String? = null,
        disposition: OpenDisposition? = null,
        splitSize: SplitPaneSize? = null,
    ): String?
    fun formatInviteHttpsUrl(token: String): String?
    fun formatInviteAppUrl(token: String): String?
    fun formatPairHttpsUrl(token: String): String?
    fun formatPairAppUrl(token: String): String?
    fun extractCapabilityUrl(rawText: String): String?
}

sealed class ParsedSpitiLink {
    data class GroupInvite(val token: String, val canonicalHttpsUrl: String, val deepLinkUrl: String) : ParsedSpitiLink()
    data class DevicePairing(val token: String, val canonicalHttpsUrl: String, val deepLinkUrl: String) : ParsedSpitiLink()
    data class NoteDeepLink(
        val workspaceAddress: SpitiWorkspaceAddress,
        val path: String,
        val itemId: String? = null,
        val disposition: OpenDisposition = OpenDisposition.CURRENT_PANE,
        val splitSize: SplitPaneSize? = null,
        val canonicalUrl: String,
    ) : ParsedSpitiLink()
}

object NotesInviteLinkParser {
    @Volatile
    var deepLinkCodec: SpitiDeepLinkCodec = UninitializedDeepLinkCodec

    fun buildInviteHttpsUrl(token: String): String =
        requireNotNull(deepLinkCodec.formatInviteHttpsUrl(token)) { "Invalid invite token" }

    fun buildInviteAppUrl(token: String): String =
        requireNotNull(deepLinkCodec.formatInviteAppUrl(token)) { "Invalid invite token" }

    fun buildPairHttpsUrl(token: String): String =
        requireNotNull(deepLinkCodec.formatPairHttpsUrl(token)) { "Invalid pairing token" }

    fun buildPairAppUrl(token: String): String =
        requireNotNull(deepLinkCodec.formatPairAppUrl(token)) { "Invalid pairing token" }

    fun buildNoteUrl(
        groupId: String?,
        logicalPath: String,
        itemId: String? = null,
        disposition: OpenDisposition? = null,
        splitSize: SplitPaneSize? = null,
    ): String? {
        val address = deepLinkCodec.workspaceAddressForGroupId(groupId)
        return deepLinkCodec.formatNoteUrl(address, logicalPath, itemId, disposition, splitSize)
    }

    fun parse(rawUrl: String): ParsedSpitiLink? =
        deepLinkCodec.parseSpitiUrl(rawUrl)

    fun parseGroupInvite(rawUrl: String): ParsedSpitiLink.GroupInvite? =
        parse(rawUrl) as? ParsedSpitiLink.GroupInvite

    fun parseDevicePairing(rawUrl: String): ParsedSpitiLink.DevicePairing? =
        parse(rawUrl) as? ParsedSpitiLink.DevicePairing

    fun parseNoteDeepLink(rawUrl: String): ParsedSpitiLink.NoteDeepLink? =
        parse(rawUrl) as? ParsedSpitiLink.NoteDeepLink

    fun isSpitiNoteUrl(rawUrl: String?): Boolean =
        rawUrl?.let { parseNoteDeepLink(it) != null } == true

    fun extractInviteOrPairUrl(rawText: String): String? =
        deepLinkCodec.extractCapabilityUrl(rawText)
}

/**
 * Fails loudly if `NotesInviteLinkParser.deepLinkCodec` is invoked before `SpitiApplication`
 * wires `SpitiDeepLinkNativeCodec`.
 */
private object UninitializedDeepLinkCodec : SpitiDeepLinkCodec {
    private fun unconfigured(): Nothing = error(
        "NotesInviteLinkParser.deepLinkCodec must be wired to SpitiDeepLinkNativeCodec before use."
    )

    override fun workspaceAddressForGroupId(groupId: String?): SpitiWorkspaceAddress = unconfigured()
    override fun groupIdForWorkspaceAddress(address: SpitiWorkspaceAddress): String? = unconfigured()
    override fun formatWorkspaceAddressWireHost(address: SpitiWorkspaceAddress): String = unconfigured()
    override fun parseSpitiUrl(rawUrl: String): ParsedSpitiLink? = unconfigured()
    override fun formatNoteUrl(
        workspaceAddress: SpitiWorkspaceAddress,
        path: String,
        itemId: String?,
        disposition: OpenDisposition?,
        splitSize: SplitPaneSize?,
    ): String? = unconfigured()
    override fun formatInviteHttpsUrl(token: String): String? = unconfigured()
    override fun formatInviteAppUrl(token: String): String? = unconfigured()
    override fun formatPairHttpsUrl(token: String): String? = unconfigured()
    override fun formatPairAppUrl(token: String): String? = unconfigured()
    override fun extractCapabilityUrl(rawText: String): String? = unconfigured()
}
