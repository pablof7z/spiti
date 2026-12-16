package io.f7z.spiti.domain.views

import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.markdown.WorkspaceHashtags
import io.f7z.spiti.domain.workspace.WorkspacePath
import java.time.Instant
import java.util.Locale

data class ContactRecord(
    val notePath: String,
    val name: String,
    val role: String? = null,
    val phone: String? = null,
    val email: String? = null,
    val address: String? = null,
    val tags: List<String> = emptyList(),
    val extraDetailsMarkdown: String = ""
)

data class LabeledContactValue(
    val label: String? = null,
    val value: String
)

data class LabeledPostalAddress(
    val label: String? = null,
    val formattedAddress: String
)

data class ContactImportInput(
    val displayName: String? = null,
    val givenName: String? = null,
    val familyName: String? = null,
    val nickname: String? = null,
    val organizationName: String? = null,
    val jobTitle: String? = null,
    val phones: List<LabeledContactValue> = emptyList(),
    val emails: List<LabeledContactValue> = emptyList(),
    val addresses: List<LabeledPostalAddress> = emptyList(),
    val urls: List<LabeledContactValue> = emptyList()
)

data class ImportedContact(
    val name: String,
    val role: String,
    val phone: String,
    val email: String,
    val address: String,
    val notes: String
)

object ContactRecordMapper {
    fun extract(input: ContactImportInput): ImportedContact {
        val formattedFullName = input.displayName?.trim()?.takeIf { it.isNotEmpty() }
            ?: listOfNotNull(
                input.givenName?.trim()?.takeIf { it.isNotEmpty() },
                input.familyName?.trim()?.takeIf { it.isNotEmpty() }
            ).joinToString(" ")

        val organizationName = input.organizationName?.trim().orEmpty()
        val jobTitle = input.jobTitle?.trim().orEmpty()
        val nickname = input.nickname?.trim().orEmpty()

        val phoneEntries = input.phones.mapNotNull { entry ->
            val v = entry.value.trim()
            if (v.isEmpty()) null else entry.label to v
        }
        val emailEntries = input.emails.mapNotNull { entry ->
            val v = entry.value.trim()
            if (v.isEmpty()) null else entry.label to v
        }
        val addressEntries = input.addresses.mapNotNull { entry ->
            val single = singleLineAddress(entry.formattedAddress)
            if (single.isEmpty()) null else entry.label to single
        }
        val urlEntries = input.urls.mapNotNull { entry ->
            val v = entry.value.trim()
            if (v.isEmpty()) null else entry.label to v
        }

        val primaryPhone = phoneEntries.firstOrNull()?.second.orEmpty()
        val primaryEmail = emailEntries.firstOrNull()?.second.orEmpty()
        val primaryAddress = addressEntries.firstOrNull()?.second.orEmpty()

        val name = when {
            formattedFullName.isNotEmpty() -> formattedFullName
            organizationName.isNotEmpty() -> organizationName
            nickname.isNotEmpty() -> nickname
            primaryEmail.isNotEmpty() -> primaryEmail
            primaryPhone.isNotEmpty() -> primaryPhone
            else -> "Imported Contact"
        }

        val includeOrgInRole = organizationName.isNotEmpty() && !name.equals(organizationName, ignoreCase = true)
        val role = listOf(jobTitle, if (includeOrgInRole) organizationName else "")
            .filter { it.isNotEmpty() }
            .joinToString(", ")

        val noteLines = mutableListOf<String>()
        for ((label, value) in phoneEntries.drop(1)) {
            noteLines.add("- ${normalizedLabel(label, "Other")} phone: $value")
        }
        for ((label, value) in emailEntries.drop(1)) {
            noteLines.add("- ${normalizedLabel(label, "Other")} email: $value")
        }
        for ((label, value) in addressEntries.drop(1)) {
            noteLines.add("- ${normalizedLabel(label, "Other")} address: $value")
        }
        for ((label, value) in urlEntries) {
            noteLines.add("- ${websiteLabel(label)}: $value")
        }

        return ImportedContact(
            name = name,
            role = role,
            phone = primaryPhone,
            email = primaryEmail,
            address = primaryAddress,
            notes = noteLines.joinToString("\n")
        )
    }

    fun singleLineAddress(raw: String): String = raw
        .replace("\r\n", "\n")
        .replace("\r", "\n")
        .split('\n')
        .map { it.trim() }
        .filter { it.isNotEmpty() }
        .joinToString(", ")

    fun toContactMarkdown(
        contact: ImportedContact,
        createdAt: Instant? = null,
        createdByReference: String? = null
    ): String {
        val effectiveName = contact.name.trim().ifEmpty { "New Contact" }
        val trimmedNotes = contact.notes.trim()
        val body = if (trimmedNotes.isEmpty()) {
            "# $effectiveName\n"
        } else {
            "# $effectiveName\n\n$trimmedNotes\n"
        }

        var content = NoteDocument(body).settingType("contact")
        if (createdAt != null) {
            content = NoteDocument(content).settingCreatedAt(createdAt)
        }
        if (!createdByReference.isNullOrBlank()) {
            content = NoteDocument(content)
                .settingPerson(NoteDocument.PersonField.CREATED_BY, createdByReference)
        }

        val normalizedAddress = singleLineAddress(contact.address)
        val fields = listOf(
            "phone" to contact.phone.trim(),
            "email" to contact.email.trim(),
            "role" to contact.role.trim(),
            "address" to normalizedAddress
        )
        for ((key, value) in fields) {
            if (value.isNotEmpty()) {
                content = NoteDocument(content).settingProperty(key = key, value = value)
            }
        }
        return content
    }

    fun fromNoteDocument(notePath: String, markdown: String): ContactRecord? {
        val doc = NoteDocument(markdown)
        if (!doc.isContact) return null
        val bodyLines = doc.body.replace("\r\n", "\n").replace("\r", "\n").lines()
        val headingLine = bodyLines.firstOrNull { it.trim().startsWith("# ") }
        val name = headingLine?.trim()?.removePrefix("# ")?.trim()?.takeIf { it.isNotEmpty() }
            ?: WorkspacePath.displayName(notePath)
        val extraDetails = bodyLines
            .dropWhile { it.trim().isEmpty() || it == headingLine }
            .joinToString("\n")
            .trim()
        return ContactRecord(
            notePath = notePath,
            name = name,
            role = doc.propertyValue("role") ?: doc.propertyValue("company"),
            phone = doc.propertyValue("phone"),
            email = doc.propertyValue("email"),
            address = doc.propertyValue("address"),
            tags = WorkspaceHashtags.extract(doc.body),
            extraDetailsMarkdown = extraDetails
        )
    }

    private fun normalizedLabel(rawLabel: String?, fallback: String): String {
        val trimmed = rawLabel?.trim()?.takeIf { it.isNotEmpty() } ?: return fallback
        return trimmed.replaceFirstChar { if (it.isLowerCase()) it.titlecase(Locale.ROOT) else it.toString() }
    }

    private fun websiteLabel(rawLabel: String?): String {
        val trimmed = rawLabel?.trim()?.takeIf { it.isNotEmpty() } ?: return "Website"
        val lower = trimmed.lowercase(Locale.ROOT)
        if (lower == "home page" || lower == "homepage") return "Website"
        return trimmed.replaceFirstChar { if (it.isLowerCase()) it.titlecase(Locale.ROOT) else it.toString() }
    }
}
