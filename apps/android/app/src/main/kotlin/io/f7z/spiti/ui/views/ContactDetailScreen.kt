package io.f7z.spiti.ui.views

import android.content.ActivityNotFoundException
import android.content.Intent
import android.net.Uri
import androidx.compose.foundation.ExperimentalFoundationApi
import androidx.compose.foundation.combinedClickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.widthIn
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Call
import androidx.compose.material.icons.filled.Email
import androidx.compose.material.icons.filled.Language
import androidx.compose.material.icons.filled.Place
import androidx.compose.material.icons.filled.Sms
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.key
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.graphics.vector.ImageVector
import androidx.compose.ui.platform.LocalClipboardManager
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.AnnotatedString
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextAlign
import androidx.compose.ui.unit.dp
import androidx.compose.ui.unit.sp
import io.f7z.spiti.domain.markdown.NoteDocument
import io.f7z.spiti.domain.workspace.HouseholdMember
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.ui.editor.LocalResolveEmbedAsset
import io.f7z.spiti.ui.editor.WorkspaceMedia
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.state.WorkspaceUiState
import io.f7z.spiti.ui.editor.ContactMessagingUri
import io.f7z.spiti.ui.editor.FullScreenPhotoViewerDialog
import io.f7z.spiti.ui.editor.MarkdownReadContent
import io.f7z.spiti.ui.editor.PhotoLightboxPayload
import io.f7z.spiti.ui.shell.ProfileAvatar
import io.f7z.spiti.ui.shell.rememberWorkspaceExternalLinkOpener
import io.f7z.spiti.ui.theme.buildSpitiTypography
import java.util.Locale

internal enum class ContactAction(val label: String, val icon: ImageVector) {
    Call("Call", Icons.Default.Call),
    Message("Message", Icons.Default.Sms),
    WhatsApp("WhatsApp", Icons.Default.Sms),
    Viber("Viber", Icons.Default.Sms),
    Email("Email", Icons.Default.Email),
    Maps("Maps", Icons.Default.Place),
    Website("Website", Icons.Default.Language),
}

private const val VIBER_PACKAGE = "com.viber.voip"

internal fun ContactAction.intent(value: String): Intent? = when (this) {
    ContactAction.Call -> ContactMessagingUri.call(value)?.let { Intent(Intent.ACTION_DIAL, it) }
    ContactAction.Message -> ContactMessagingUri.normalizedPhone(value).takeIf { it.any(Char::isDigit) }
        ?.let { Intent(Intent.ACTION_SENDTO, Uri.fromParts("smsto", it, null)) }
    ContactAction.WhatsApp -> ContactMessagingUri.whatsApp(value)?.let { Intent(Intent.ACTION_VIEW, it) }
    ContactAction.Viber -> ContactMessagingUri.normalizedPhone(value).takeIf { it.any(Char::isDigit) }
        ?.let { phone ->
            val route = Uri.Builder().scheme("viber").authority("chat").appendQueryParameter("number", phone).build()
            Intent(Intent.ACTION_VIEW, route).setPackage(VIBER_PACKAGE)
        }
    ContactAction.Email -> ContactMessagingUri.email(value)?.let { Intent(Intent.ACTION_SENDTO, it) }
    ContactAction.Maps -> value.trim().takeIf(String::isNotEmpty)?.let { address ->
        Intent(Intent.ACTION_VIEW, Uri.parse("geo:0,0?q=${Uri.encode(address)}"))
    }
    ContactAction.Website -> ContactMessagingUri.web(value)?.let { Intent(Intent.ACTION_VIEW, it) }
}

private val fieldActions = mapOf(
    "phone" to ContactAction.Call,
    "mobile" to ContactAction.Call,
    "tel" to ContactAction.Call,
    "telephone" to ContactAction.Call,
    "cell" to ContactAction.Call,
    "email" to ContactAction.Email,
    "mail" to ContactAction.Email,
    "address" to ContactAction.Maps,
    "location" to ContactAction.Maps,
    "website" to ContactAction.Website,
    "url" to ContactAction.Website,
    "web" to ContactAction.Website,
    "link" to ContactAction.Website,
)

private val fieldOrder = fieldActions.keys.toList() + listOf("role", "company")

private data class ContactField(val label: String, val value: String, val action: ContactAction? = null)

private fun detailFields(document: NoteDocument, roster: HouseholdRoster?): List<ContactField> = buildList {
    document.customProperties
        .filterNot { it.id == "type" && it.value.trim().equals("contact", ignoreCase = true) }
        .sortedBy { property -> fieldOrder.indexOf(property.id).takeIf { it >= 0 } ?: fieldOrder.size }
        .forEach { property ->
            val value = property.value.trim()
            if (value.isNotEmpty()) {
                val action = fieldActions[property.id]?.takeIf { it.intent(value) != null }
                add(ContactField(property.key.replaceFirstChar { it.titlecase(Locale.ROOT) }, value, action))
            }
        }
    document.dueDateString?.let { add(ContactField("Due", it)) }
    document.calendarDateString?.let { add(ContactField("Date", it)) }
    document.assignedTo?.let { reference ->
        val name = roster?.let { it.memberForReference(reference)?.choiceLabel(it) }
            ?: HouseholdMember.fallbackName(reference)
        add(ContactField("Assigned to", name))
    }
}

@OptIn(ExperimentalLayoutApi::class, ExperimentalFoundationApi::class)
@Composable
fun ContactDetailScreen(
    notePath: String,
    state: WorkspaceUiState,
    readAssetBytes: (String) -> ByteArray?,
    onOpenNote: (String) -> Unit,
    onOpenTag: (String) -> Unit,
    onEdit: () -> Unit,
    modifier: Modifier = Modifier,
) = key(state.activeGroupId, notePath) {
    val context = LocalContext.current
    val clipboard = LocalClipboardManager.current
    val onOpenExternalUrl = rememberWorkspaceExternalLinkOpener()
    val markdown = state.notesMap[notePath].orEmpty()
    val document = remember(markdown) { NoteDocument(markdown) }
    val title = document.title?.takeIf(String::isNotBlank) ?: WorkspacePath.displayName(notePath)
    val subtitle = remember(document) {
        listOfNotNull(document.propertyValue("role"), document.propertyValue("company"))
            .map(String::trim).filter(String::isNotEmpty).joinToString(" · ")
    }
    val fields = remember(document, state.roster) { detailFields(document, state.roster) }
    val notes = remember(document) {
        val lines = document.body.lineSequence().dropWhile(String::isBlank)
        val withoutTitle = if (document.title != null) lines.drop(1) else lines
        withoutTitle.dropWhile(String::isBlank).joinToString("\n").trimEnd()
    }
    val appearance = state.resolvedAppearance(notePath)
    val typography = remember(appearance) { buildSpitiTypography(appearance) }
    val resolveEmbedAsset = LocalResolveEmbedAsset.current
    val avatarPath = remember(document, notePath, resolveEmbedAsset) {
        WorkspaceMedia.resolveIconAsset(document.propertyValue("icon"), notePath, resolveEmbedAsset)
    }
    val avatar = remember(avatarPath, state.assetRevision) { avatarPath?.let(readAssetBytes) }
    var launchError by remember { mutableStateOf<String?>(null) }
    var showMessages by remember { mutableStateOf(false) }
    var lightbox by remember { mutableStateOf<PhotoLightboxPayload?>(null) }

    fun launch(action: ContactAction, value: String) {
        val intent = action.intent(value) ?: return
        try {
            context.startActivity(intent)
        } catch (_: ActivityNotFoundException) {
            launchError = action.label
        } catch (_: SecurityException) {
            launchError = action.label
        }
    }

    MaterialTheme(typography = typography) {
        Box(
            modifier = modifier.fillMaxSize().verticalScroll(rememberScrollState()).testTag("contact-detail-view"),
            contentAlignment = Alignment.TopCenter,
        ) {
            Column(
                modifier = Modifier.widthIn(max = 720.dp).fillMaxWidth().padding(20.dp),
                verticalArrangement = Arrangement.spacedBy(16.dp),
            ) {
                Column(
                    modifier = Modifier.fillMaxWidth(),
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    val emoji = document.icon
                    if (emoji == null) {
                        ProfileAvatar(avatarBytes = avatar, name = title, size = 72.dp)
                    } else {
                        Surface(
                            modifier = Modifier.size(72.dp),
                            shape = CircleShape,
                            color = MaterialTheme.colorScheme.surfaceContainer,
                        ) {
                            Box(contentAlignment = Alignment.Center) { Text(emoji, fontSize = 42.sp) }
                        }
                    }
                    Text(
                        text = title,
                        style = MaterialTheme.typography.headlineLarge,
                        fontWeight = FontWeight.Bold,
                        textAlign = TextAlign.Center,
                    )
                    if (subtitle.isNotBlank()) {
                        Text(subtitle, color = MaterialTheme.colorScheme.onSurfaceVariant, textAlign = TextAlign.Center)
                    }
                    if (state.canMutateGroupSettings) {
                        TextButton(onClick = onEdit, modifier = Modifier.testTag("contact-detail-edit")) {
                            Text("Edit")
                        }
                    }
                }

                val actions = listOf(ContactAction.Call, ContactAction.Email, ContactAction.Maps, ContactAction.Website)
                    .mapNotNull { action -> fields.firstOrNull { it.action == action } }
                if (actions.isNotEmpty()) {
                    FlowRow(
                        modifier = Modifier.fillMaxWidth(),
                        horizontalArrangement = Arrangement.spacedBy(8.dp, Alignment.CenterHorizontally),
                        verticalArrangement = Arrangement.spacedBy(4.dp),
                    ) {
                        for (field in actions) {
                            val action = requireNotNull(field.action)
                            ContactActionButton(action) { launch(action, field.value) }
                            if (action == ContactAction.Call) {
                                Box {
                                    ContactActionButton(ContactAction.Message) { showMessages = true }
                                    DropdownMenu(expanded = showMessages, onDismissRequest = { showMessages = false }) {
                                        val viber = ContactAction.Viber.intent(field.value)
                                        val choices = buildList {
                                            add(ContactAction.Message)
                                            add(ContactAction.WhatsApp)
                                            if (viber?.resolveActivity(context.packageManager) != null) add(ContactAction.Viber)
                                        }
                                        for (choice in choices) {
                                            DropdownMenuItem(
                                                text = { Text(if (choice == ContactAction.Message) "Messages" else choice.label) },
                                                leadingIcon = { Icon(choice.icon, contentDescription = null) },
                                                onClick = {
                                                    showMessages = false
                                                    launch(choice, field.value)
                                                },
                                            )
                                        }
                                    }
                                }
                            }
                        }
                    }
                }

                if (fields.isNotEmpty()) {
                    Card {
                        fields.forEachIndexed { index, field ->
                            if (index > 0) HorizontalDivider()
                            ListItem(
                                headlineContent = { Text(field.value) },
                                overlineContent = { Text(field.label) },
                                modifier = Modifier.combinedClickable(
                                    onClick = {
                                        val action = field.action
                                        if (action != null) launch(action, field.value)
                                        else clipboard.setText(AnnotatedString(field.value))
                                    },
                                    onClickLabel = field.action?.label ?: "Copy ${field.label}",
                                    onLongClick = { clipboard.setText(AnnotatedString(field.value)) },
                                    onLongClickLabel = "Copy ${field.label}",
                                ),
                            )
                        }
                    }
                }

                if (notes.isNotEmpty()) {
                    Column(verticalArrangement = Arrangement.spacedBy(8.dp)) {
                        Text("Notes", style = MaterialTheme.typography.titleSmall)
                        MarkdownReadContent(
                            markdown = notes,
                            sourcePath = notePath,
                            notesMap = state.notesMap,
                            roster = state.roster,
                            assetRevision = state.assetRevision,
                            readAssetBytes = readAssetBytes,
                            onOpenLightbox = { assetPath, alt -> lightbox = PhotoLightboxPayload(assetPath, alt) },
                            onOpenNote = onOpenNote,
                            onOpenTag = onOpenTag,
                            onOpenExternalUrl = onOpenExternalUrl,
                        )
                    }
                }
            }
        }
    }

    lightbox?.let { payload ->
        FullScreenPhotoViewerDialog(payload, state.assetRevision, readAssetBytes, onDismiss = { lightbox = null })
    }
    launchError?.let { action ->
        AlertDialog(
            title = { Text("Couldn't open ${action.lowercase(Locale.ROOT)}") },
            text = { Text("Copy the contact detail to use it in another app.") },
            onDismissRequest = { launchError = null },
            confirmButton = { TextButton(onClick = { launchError = null }) { Text("Done") } },
        )
    }
}

@Composable
private fun ContactActionButton(action: ContactAction, onClick: () -> Unit) {
    FilledTonalButton(
        onClick = onClick,
        modifier = Modifier.testTag("contact-action-${action.name.lowercase(Locale.ROOT)}"),
    ) {
        Icon(action.icon, contentDescription = null, modifier = Modifier.padding(end = 6.dp).size(18.dp))
        Text(action.label)
    }
}
