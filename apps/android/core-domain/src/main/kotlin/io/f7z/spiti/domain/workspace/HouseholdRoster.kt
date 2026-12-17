package io.f7z.spiti.domain.workspace

import io.f7z.spiti.domain.markdown.MemberReference
import io.f7z.spiti.domain.markdown.RosterLookup
import io.f7z.spiti.domain.markdown.RosterMember

data class HouseholdMember(
    val id: String,
    val name: String,
    val detail: String?,
    val active: Boolean,
    val avatarBytes: ByteArray? = null,
    val endpoints: List<String> = emptyList(),
    val hidden: Boolean = false,
) {
    val reference: String
        get() = formatReference(name)

    fun reference(inRoster: HouseholdRoster): String =
        formatReference(choiceLabel(inRoster))

    private fun formatReference(displayName: String): String {
        val label = displayName
            .replace("[", "\uFF3B")
            .replace("]", "\uFF3D")
            .replace("\r\n", "\n")
            .replace("\r", "\n")
            .split('\n')
            .joinToString(" ")
        return "[@$label](household-member:${id.lowercase()})"
    }

    fun choiceLabel(inRoster: HouseholdRoster): String {
        val matching = inRoster.members.filter { it.name.equals(name, ignoreCase = true) }
        if (matching.size <= 1) return name
        if (!detail.isNullOrEmpty() && matching.count { it.detail == detail } == 1) {
            return "$name ($detail)"
        }
        val suffix = id.takeLast(8)
        val label = if (matching.count { it.id.endsWith(suffix, ignoreCase = true) } == 1) {
            suffix
        } else {
            id
        }
        return "$name ($label)"
    }

    override fun equals(other: Any?): Boolean {
        if (this === other) return true
        if (other !is HouseholdMember) return false
        return id.equals(other.id, ignoreCase = true) &&
            name == other.name &&
            detail == other.detail &&
            active == other.active &&
            hidden == other.hidden &&
            (avatarBytes contentEquals other.avatarBytes) &&
            endpoints == other.endpoints
    }

    override fun hashCode(): Int {
        var result = id.lowercase().hashCode()
        result = 31 * result + name.hashCode()
        result = 31 * result + (detail?.hashCode() ?: 0)
        result = 31 * result + active.hashCode()
        result = 31 * result + hidden.hashCode()
        result = 31 * result + (avatarBytes?.contentHashCode() ?: 0)
        result = 31 * result + endpoints.hashCode()
        return result
    }

    companion object {
        fun idForReference(reference: String): String? {
            if (!reference.startsWith("[@") || !reference.endsWith(")")) return null
            val sep = reference.lastIndexOf("](household-member:")
            if (sep < 0) return null
            val rawId = reference.substring(sep + "](household-member:".length, reference.length - 1)
            return MemberReference.parseUuid(rawId)
        }

        fun fallbackName(reference: String): String {
            if (idForReference(reference) == null) return reference
            val sep = reference.lastIndexOf("](household-member:")
            if (sep < 2) return reference
            return reference.substring(2, sep)
        }
    }
}

data class PresenceInput(
    val endpoint: String,
    val name: String,
    val editing: Boolean,
    val selectionStart: Int? = null,
    val selectionEnd: Int? = null,
    val externalSystem: String? = null,
    val externalId: String? = null,
)

data class HouseholdRoster(
    val currentMemberId: String?,
    val members: List<HouseholdMember>
) {
    val choices: List<HouseholdMember>
        get() = members
            .filter { it.active && !it.hidden }
            .sortedWith { lhs, rhs ->
                val cmp = DomainCollator.compareStandard(lhs.name, rhs.name)
                if (cmp != 0) cmp else lhs.id.compareTo(rhs.id, ignoreCase = true)
            }

    val currentMember: HouseholdMember?
        get() {
            val targetId = currentMemberId ?: return null
            return members.firstOrNull { it.id.equals(targetId, ignoreCase = true) && it.active }
        }

    fun memberForReference(reference: String): HouseholdMember? {
        val id = HouseholdMember.idForReference(reference) ?: return null
        return memberById(id)
    }

    fun memberById(id: String): HouseholdMember? =
        members.firstOrNull { it.id.equals(id, ignoreCase = true) }

    fun memberForEndpoint(endpoint: String): HouseholdMember? =
        members.firstOrNull { endpoint in it.endpoints }

    fun asRosterLookup(): RosterLookup = RosterLookup(
        currentMemberId = currentMemberId,
        members = members.map { RosterMember(it.id, it.name, it.detail, it.active, it.hidden) },
    )

    fun avatarBytesForAuthor(
        authorId: String?,
        isLocalDevice: Boolean,
        localAvatarBytes: ByteArray?
    ): ByteArray? {
        if (authorId != null) {
            if (currentMemberId != null && authorId.equals(currentMemberId, ignoreCase = true)) {
                return localAvatarBytes ?: currentMember?.avatarBytes
            }
            return memberById(authorId)?.avatarBytes
        }
        if (isLocalDevice) {
            return localAvatarBytes ?: currentMember?.avatarBytes
        }
        return null
    }

    fun avatarBytesForPeerEndpoint(endpoint: String, fallbackName: String): ByteArray? {
        memberForEndpoint(endpoint)?.let { return it.avatarBytes }
        val matching = choices.filter { it.name.equals(fallbackName, ignoreCase = true) }
        return if (matching.size == 1) matching[0].avatarBytes else null
    }

    /**
     * Filters out presence from the current member's own devices and collapses multiple
     * simultaneous devices of any remote member to at most one entry (preferring active
     * editing, then non-null selection, then stable order).
     */
    fun deduplicatedPresence(rawPeers: List<PresenceInput>): List<PresenceInput> {
        val bestByKey = mutableMapOf<String, PresenceInput>()
        val keyOrder = mutableListOf<String>()

        for (peer in rawPeers) {
            val resolved = memberForEndpoint(peer.endpoint)
            if (resolved != null && (!resolved.active || resolved.hidden)) continue
            val isExternal = peer.externalSystem != null && peer.externalId != null
            if (!isExternal && currentMemberId != null && resolved?.id?.equals(currentMemberId, ignoreCase = true) == true) {
                continue
            }
            val key = if (isExternal) {
                "ext:${peer.endpoint}:${peer.externalSystem}:${peer.externalId}"
            } else {
                resolved?.id?.lowercase() ?: "endpoint:${peer.endpoint}"
            }
            val normalized = PresenceInput(
                endpoint = key,
                name = if (isExternal) peer.name else (resolved?.name ?: peer.name),
                editing = peer.editing,
                selectionStart = peer.selectionStart,
                selectionEnd = peer.selectionEnd,
                externalSystem = peer.externalSystem,
                externalId = peer.externalId,
            )
            val existing = bestByKey[key]
            if (existing != null) {
                val prefersNew = (normalized.editing && !existing.editing) ||
                    (normalized.editing == existing.editing &&
                        normalized.selectionStart != null &&
                        existing.selectionStart == null)
                if (prefersNew) {
                    bestByKey[key] = normalized
                }
            } else {
                bestByKey[key] = normalized
                keyOrder.add(key)
            }
        }
        return keyOrder.mapNotNull { bestByKey[it] }
    }
}
