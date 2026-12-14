package io.f7z.spiti.ui.views

import android.content.Context
import android.net.Uri
import android.provider.ContactsContract
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.background
import androidx.compose.foundation.border
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.PaddingValues
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.imePadding
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.layout.width
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.CircleShape
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.text.KeyboardOptions
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.Add
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Contacts
import androidx.compose.material.icons.filled.FilterList
import androidx.compose.material.icons.filled.PersonAdd
import androidx.compose.material.icons.filled.Search
import androidx.compose.material.icons.filled.Warning
import androidx.compose.material3.Button
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilledTonalButton
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.InputChip
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedButton
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.alpha
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.input.KeyboardCapitalization
import androidx.compose.ui.text.input.KeyboardType
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.views.ContactImportInput
import io.f7z.spiti.domain.views.ContactRecordMapper
import io.f7z.spiti.domain.views.ImportedContact
import io.f7z.spiti.domain.views.LabeledContactValue
import io.f7z.spiti.domain.views.LabeledPostalAddress
import io.f7z.spiti.domain.views.SavedViewStickyRetention
import io.f7z.spiti.domain.workspace.HouseholdRoster
import io.f7z.spiti.domain.workspace.WorkspaceEntrySummary
import io.f7z.spiti.domain.workspace.WorkspaceIndex
import io.f7z.spiti.domain.workspace.WorkspacePath
import io.f7z.spiti.domain.workspace.WorkspaceScope
import io.f7z.spiti.domain.workspace.WorkspaceTagSummary
import io.f7z.spiti.ui.theme.SpitiColors
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import java.text.Normalizer
import java.time.Instant
import java.util.Locale

private data class ContactAlphaSection(
    val letter: String,
    val contacts: List<WorkspaceEntrySummary>,
)

@OptIn(ExperimentalMaterial3Api::class, ExperimentalLayoutApi::class)
@Composable
fun ContactsScreen(
    index: WorkspaceIndex,
    notesMap: Map<String, String> = emptyMap(),
    roster: HouseholdRoster? = null,
    activeScope: WorkspaceScope = WorkspaceScope.home,
    existingPaths: Set<String> = notesMap.keys,
    overrideContacts: List<WorkspaceEntrySummary>? = null,
    nonMatchingPaths: Set<String> = emptySet(),
    embeddedInSavedView: Boolean = false,
    isReadOnly: Boolean = false,
    searchQueryOverride: String? = null,
    statusMessage: String? = null,
    onOpenContact: (String) -> Unit,
    onCreateContactNote: (path: String, markdown: String) -> Unit,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    val coroutineScope = rememberCoroutineScope()

    var searchQuery by remember(activeScope.rootPath) { mutableStateOf("") }
    var selectedTags by remember(activeScope.rootPath) { mutableStateOf(emptySet<String>()) }
    var showingTagFilter by remember { mutableStateOf(false) }
    var showingNewContact by remember { mutableStateOf(false) }
    var addMenuExpanded by remember { mutableStateOf(false) }
    var importError by remember { mutableStateOf<String?>(null) }

    val effectiveQuery = searchQueryOverride ?: searchQuery
    val scopedContacts = remember(index, activeScope, overrideContacts) {
        overrideContacts ?: index.contacts(activeScope)
    }
    val scopedTags = remember(index, activeScope) {
        index.contactTags(activeScope)
    }

    val filteredContacts = remember(
        index,
        effectiveQuery,
        selectedTags,
        activeScope,
        notesMap,
        overrideContacts,
    ) {
        if (overrideContacts != null) {
            val allowedPaths = overrideContacts.mapTo(mutableSetOf()) { it.path.lowercase(Locale.ROOT) }
            if (effectiveQuery.trim().isEmpty() && selectedTags.isEmpty()) {
                overrideContacts
            } else {
                index.search(
                    query = effectiveQuery,
                    selectedTags = selectedTags,
                    contactsOnly = true,
                    scope = activeScope,
                    textForPath = { notesMap[it].orEmpty() },
                ).filter { it.path.lowercase(Locale.ROOT) in allowedPaths }
            }
        } else {
            index.search(
                query = effectiveQuery,
                selectedTags = selectedTags,
                contactsOnly = true,
                scope = activeScope,
                textForPath = { notesMap[it].orEmpty() },
            )
        }
    }

    val sections = remember(filteredContacts) { groupContactsByInitial(filteredContacts) }
    val newContactDir = if (activeScope.isHome) "contacts" else activeScope.companionDirectory

    val createAndOpenContact: (ImportedContact) -> Unit = { imported ->
        val createdByRef = roster?.currentMember?.reference(roster)
        val markdown = ContactRecordMapper.toContactMarkdown(
            contact = imported,
            createdAt = Instant.now(),
            createdByReference = createdByRef,
        )
        val path = uniqueContactPath(
            name = imported.name,
            directory = newContactDir,
            existingPaths = existingPaths,
        )
        onCreateContactNote(path, markdown)
        onOpenContact(path)
    }

    val pickContactLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.PickContact(),
    ) { contactUri ->
        if (contactUri == null) return@rememberLauncherForActivityResult
        coroutineScope.launch {
            val loaded = withContext(Dispatchers.IO) {
                readPickedContactInput(context, contactUri)
            }
            loaded.onSuccess { input ->
                importError = null
                val imported = ContactRecordMapper.extract(input)
                createAndOpenContact(imported)
            }.onFailure { err ->
                importError = err.message ?: "Couldn't read selected contact."
            }
        }
    }

    Column(modifier = modifier.fillMaxSize()) {
        if (!statusMessage.isNullOrBlank()) {
            Surface(
                color = MaterialTheme.colorScheme.surfaceContainerHigh,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Row(
                    modifier = Modifier.padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    Icon(
                        imageVector = Icons.Default.Warning,
                        contentDescription = null,
                        tint = SpitiColors.WarningLight,
                        modifier = Modifier.size(16.dp),
                    )
                    Text(text = statusMessage, style = MaterialTheme.typography.bodySmall)
                }
            }
        }

        if (importError != null) {
            Surface(
                color = MaterialTheme.colorScheme.errorContainer,
                modifier = Modifier.fillMaxWidth(),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 8.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Text(
                        text = importError!!,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onErrorContainer,
                        modifier = Modifier.weight(1f),
                    )
                    IconButton(onClick = { importError = null }) {
                        Icon(
                            imageVector = Icons.Default.Close,
                            contentDescription = "Dismiss",
                            tint = MaterialTheme.colorScheme.onErrorContainer,
                        )
                    }
                }
            }
        }

        // Top Search & Actions Bar
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 16.dp, vertical = 8.dp),
            verticalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(6.dp),
            ) {
                if (searchQueryOverride == null) {
                    OutlinedTextField(
                        value = searchQuery,
                        onValueChange = { searchQuery = it },
                        placeholder = { Text("Name, phone, role, or #tag") },
                        leadingIcon = { Icon(Icons.Default.Search, contentDescription = null) },
                        trailingIcon = if (searchQuery.isNotEmpty()) {
                            {
                                IconButton(onClick = { searchQuery = "" }) {
                                    Icon(Icons.Default.Close, contentDescription = "Clear search")
                                }
                            }
                        } else {
                            null
                        },
                        singleLine = true,
                        modifier = Modifier
                            .weight(1f)
                            .testTag("contacts-search-field"),
                    )
                } else {
                    Text(
                        text = "${filteredContacts.size} contacts",
                        style = MaterialTheme.typography.labelLarge,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        modifier = Modifier.weight(1f),
                    )
                }

                if (scopedTags.isNotEmpty() || selectedTags.isNotEmpty()) {
                    IconButton(
                        onClick = { showingTagFilter = true },
                        modifier = Modifier.testTag("contacts-filter-button"),
                    ) {
                        Icon(
                            imageVector = Icons.Default.FilterList,
                            contentDescription = "Filter contacts by tag",
                            tint = if (selectedTags.isNotEmpty()) {
                                MaterialTheme.colorScheme.primary
                            } else {
                                MaterialTheme.colorScheme.onSurfaceVariant
                            },
                        )
                    }
                }

                if (!isReadOnly) {
                    Box {
                        IconButton(
                            onClick = { addMenuExpanded = true },
                            modifier = Modifier.testTag("contacts-add-button"),
                        ) {
                            Icon(
                                imageVector = Icons.Default.Add,
                                contentDescription = "Add Contact",
                            )
                        }
                        DropdownMenu(
                            expanded = addMenuExpanded,
                            onDismissRequest = { addMenuExpanded = false },
                        ) {
                            DropdownMenuItem(
                                text = { Text("New Contact") },
                                leadingIcon = { Icon(Icons.Default.PersonAdd, contentDescription = null) },
                                onClick = {
                                    addMenuExpanded = false
                                    showingNewContact = true
                                },
                                modifier = Modifier.testTag("contacts-new-action"),
                            )
                            DropdownMenuItem(
                                text = { Text("Import from Contacts") },
                                leadingIcon = { Icon(Icons.Default.Contacts, contentDescription = null) },
                                onClick = {
                                    addMenuExpanded = false
                                    pickContactLauncher.launch(null)
                                },
                                modifier = Modifier.testTag("contacts-import-action"),
                            )
                        }
                    }
                }
            }

            if (selectedTags.isNotEmpty()) {
                FlowRow(
                    horizontalArrangement = Arrangement.spacedBy(6.dp),
                    verticalArrangement = Arrangement.spacedBy(6.dp),
                ) {
                    selectedTags.sorted().forEach { tag ->
                        InputChip(
                            selected = true,
                            onClick = { selectedTags = selectedTags - tag },
                            label = { Text("#$tag") },
                            trailingIcon = {
                                Icon(
                                    imageVector = Icons.Default.Close,
                                    contentDescription = "Remove #$tag",
                                    modifier = Modifier.size(16.dp),
                                )
                            },
                            modifier = Modifier.testTag("contacts-active-tag-$tag"),
                        )
                    }
                    TextButton(
                        onClick = { selectedTags = emptySet() },
                        modifier = Modifier.testTag("contacts-active-clear"),
                    ) {
                        Text("Clear")
                    }
                }
            }
        }

        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)

        if (scopedContacts.isEmpty()) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(32.dp),
                contentAlignment = Alignment.Center,
            ) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(12.dp),
                ) {
                    Icon(
                        imageVector = Icons.Default.Contacts,
                        contentDescription = null,
                        tint = MaterialTheme.colorScheme.primary,
                        modifier = Modifier.size(44.dp),
                    )
                    Text(
                        text = "No contacts yet",
                        style = MaterialTheme.typography.titleMedium,
                        modifier = Modifier.testTag("contacts-empty-label"),
                    )
                    if (!isReadOnly) {
                        Row(horizontalArrangement = Arrangement.spacedBy(10.dp)) {
                            Button(
                                onClick = { showingNewContact = true },
                                modifier = Modifier.testTag("contacts-empty-add"),
                            ) {
                                Text("Add Contact")
                            }
                            OutlinedButton(
                                onClick = { pickContactLauncher.launch(null) },
                                modifier = Modifier.testTag("contacts-empty-import"),
                            ) {
                                Text("Import")
                            }
                        }
                    }
                }
            }
        } else if (filteredContacts.isEmpty()) {
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(32.dp),
                contentAlignment = Alignment.Center,
            ) {
                Column(
                    horizontalAlignment = Alignment.CenterHorizontally,
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    Text(
                        text = "No matching contacts",
                        style = MaterialTheme.typography.titleMedium,
                    )
                    OutlinedButton(
                        onClick = {
                            searchQuery = ""
                            selectedTags = emptySet()
                        },
                    ) {
                        Text("Clear Search & Filters")
                    }
                }
            }
        } else {
            LazyColumn(
                modifier = Modifier
                    .weight(1f)
                    .fillMaxWidth()
                    .testTag("contacts-list"),
                contentPadding = PaddingValues(16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                sections.forEach { section ->
                    item(key = "contact-alpha-${section.letter}") {
                        Text(
                            text = section.letter,
                            style = MaterialTheme.typography.labelLarge,
                            fontWeight = FontWeight.Bold,
                            color = MaterialTheme.colorScheme.primary,
                            modifier = Modifier.padding(top = 6.dp, bottom = 2.dp),
                        )
                    }
                    items(
                        items = section.contacts,
                        key = { "contact-${it.path}" },
                    ) { contact ->
                        val isNonMatching = contact.path.lowercase(Locale.ROOT) in nonMatchingPaths
                        ContactRowCard(
                            contact = contact,
                            isNonMatching = isNonMatching,
                            onClick = { onOpenContact(contact.path) },
                        )
                    }
                }
            }
        }
    }

    if (showingTagFilter) {
        ContactsTagFilterSheet(
            tags = scopedTags,
            selectedTags = selectedTags,
            onToggleTag = { tag ->
                selectedTags = if (tag in selectedTags) selectedTags - tag else selectedTags + tag
            },
            onClear = { selectedTags = emptySet() },
            onDismiss = { showingTagFilter = false },
        )
    }

    if (showingNewContact) {
        NewContactSheet(
            onImportFromContacts = {
                showingNewContact = false
                pickContactLauncher.launch(null)
            },
            onCreate = { imported ->
                showingNewContact = false
                createAndOpenContact(imported)
            },
            onDismiss = { showingNewContact = false },
        )
    }
}

@Composable
private fun ContactRowCard(
    contact: WorkspaceEntrySummary,
    isNonMatching: Boolean,
    onClick: () -> Unit,
) {
    val detail = remember(contact.role, contact.phone, contact.email) {
        listOfNotNull(
            contact.role?.trim()?.takeIf { it.isNotEmpty() },
            contact.phone?.trim()?.takeIf { it.isNotEmpty() },
            contact.email?.trim()?.takeIf { it.isNotEmpty() },
        ).joinToString(" · ")
    }

    Card(
        onClick = onClick,
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        modifier = Modifier
            .fillMaxWidth()
            .alpha(if (isNonMatching) SavedViewStickyRetention.NON_MATCHING_OPACITY.toFloat() else 1f)
            .testTag("contact-row-${contact.path}"),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            ContactAvatarCircle(name = contact.title, emoji = contact.icon)
            Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
                Text(
                    text = contact.title,
                    style = MaterialTheme.typography.titleSmall,
                    fontWeight = FontWeight.SemiBold,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                if (detail.isNotEmpty()) {
                    Text(
                        text = detail,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            Icon(
                imageVector = Icons.Default.ChevronRight,
                contentDescription = "Open ${contact.title}",
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun ContactAvatarCircle(
    name: String,
    emoji: String?,
) {
    if (!emoji.isNullOrBlank()) {
        Box(
            modifier = Modifier.size(38.dp),
            contentAlignment = Alignment.Center,
        ) {
            Text(text = emoji, style = MaterialTheme.typography.titleLarge)
        }
        return
    }
    val tint = HashtagPalette.solidColor(name)
    val initials = remember(name) { contactInitials(name) }
    Box(
        modifier = Modifier
            .size(38.dp)
            .clip(CircleShape)
            .background(tint.copy(alpha = 0.16f))
            .border(BorderStroke(1.dp, tint.copy(alpha = 0.45f)), CircleShape),
        contentAlignment = Alignment.Center,
    ) {
        Text(
            text = initials,
            style = MaterialTheme.typography.labelLarge,
            fontWeight = FontWeight.SemiBold,
            color = MaterialTheme.colorScheme.onSurface,
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun ContactsTagFilterSheet(
    tags: List<WorkspaceTagSummary>,
    selectedTags: Set<String>,
    onToggleTag: (String) -> Unit,
    onClear: () -> Unit,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 20.dp, vertical = 12.dp)
                .testTag("contacts-tag-filter-sheet"),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text("Filter Contacts", style = MaterialTheme.typography.titleMedium, fontWeight = FontWeight.SemiBold)
                if (selectedTags.isNotEmpty()) {
                    TextButton(
                        onClick = onClear,
                        modifier = Modifier.testTag("contacts-filter-clear"),
                    ) {
                        Text("Clear")
                    }
                }
            }

            if (tags.isEmpty()) {
                Text(
                    text = "No tags found on contacts yet.",
                    style = MaterialTheme.typography.bodyMedium,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            } else {
                Column(
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 320.dp)
                        .verticalScroll(rememberScrollState()),
                ) {
                    tags.forEach { summary ->
                        val checked = summary.tag in selectedTags
                        Row(
                            modifier = Modifier
                                .fillMaxWidth()
                                .clip(RoundedCornerShape(8.dp))
                                .clickable { onToggleTag(summary.tag) }
                                .padding(vertical = 4.dp)
                                .testTag("contacts-tag-${summary.tag}"),
                            verticalAlignment = Alignment.CenterVertically,
                            horizontalArrangement = Arrangement.SpaceBetween,
                        ) {
                            Row(
                                verticalAlignment = Alignment.CenterVertically,
                                horizontalArrangement = Arrangement.spacedBy(8.dp),
                            ) {
                                Checkbox(
                                    checked = checked,
                                    onCheckedChange = { onToggleTag(summary.tag) },
                                )
                                Text(
                                    text = "#${summary.tag}",
                                    style = MaterialTheme.typography.bodyMedium,
                                    color = HashtagPalette.solidColor(summary.tag),
                                    fontWeight = FontWeight.Medium,
                                )
                            }
                            Text(
                                text = summary.count.toString(),
                                style = MaterialTheme.typography.labelMedium,
                                color = MaterialTheme.colorScheme.onSurfaceVariant,
                                modifier = Modifier.padding(end = 8.dp),
                            )
                        }
                    }
                }
            }

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 12.dp),
                horizontalArrangement = Arrangement.End,
            ) {
                Button(
                    onClick = onDismiss,
                    modifier = Modifier.testTag("contacts-filter-done"),
                ) {
                    Text("Done")
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun NewContactSheet(
    onImportFromContacts: () -> Unit,
    onCreate: (ImportedContact) -> Unit,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    var name by remember { mutableStateOf("") }
    var role by remember { mutableStateOf("") }
    var phone by remember { mutableStateOf("") }
    var email by remember { mutableStateOf("") }
    var address by remember { mutableStateOf("") }
    var notes by remember { mutableStateOf("") }

    val canSave = name.trim().isNotEmpty()

    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
    ) {
        Column(
            modifier = Modifier
                .fillMaxWidth()
                .imePadding()
                .verticalScroll(rememberScrollState())
                .padding(horizontal = 20.dp, vertical = 12.dp)
                .testTag("new-contact-sheet"),
            verticalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Text(
                text = "New Contact",
                style = MaterialTheme.typography.titleLarge,
                fontWeight = FontWeight.SemiBold,
            )

            FilledTonalButton(
                onClick = onImportFromContacts,
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("new-contact-import-button"),
            ) {
                Icon(Icons.Default.Contacts, contentDescription = null, modifier = Modifier.size(18.dp))
                Spacer(modifier = Modifier.width(8.dp))
                Text("Import from Contacts")
            }

            OutlinedTextField(
                value = name,
                onValueChange = { name = it },
                label = { Text("Full name") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(capitalization = KeyboardCapitalization.Words),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("new-contact-name"),
            )

            OutlinedTextField(
                value = role,
                onValueChange = { role = it },
                label = { Text("Role or company") },
                singleLine = true,
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("new-contact-role"),
            )

            OutlinedTextField(
                value = phone,
                onValueChange = { phone = it },
                label = { Text("Phone") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Phone),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("new-contact-phone"),
            )

            OutlinedTextField(
                value = email,
                onValueChange = { email = it },
                label = { Text("Email") },
                singleLine = true,
                keyboardOptions = KeyboardOptions(keyboardType = KeyboardType.Email),
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("new-contact-email"),
            )

            OutlinedTextField(
                value = address,
                onValueChange = { address = it },
                label = { Text("Address") },
                singleLine = true,
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("new-contact-address"),
            )

            OutlinedTextField(
                value = notes,
                onValueChange = { notes = it },
                label = { Text("Notes & #tags") },
                placeholder = { Text("e.g. Reliable electrician #home") },
                minLines = 2,
                maxLines = 4,
                modifier = Modifier
                    .fillMaxWidth()
                    .testTag("new-contact-notes"),
            )

            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(top = 4.dp, bottom = 12.dp),
                horizontalArrangement = Arrangement.SpaceBetween,
            ) {
                TextButton(onClick = onDismiss) {
                    Text("Cancel")
                }
                Button(
                    onClick = {
                        onCreate(
                            ImportedContact(
                                name = name.trim(),
                                role = role.trim(),
                                phone = phone.trim(),
                                email = email.trim(),
                                address = address.trim(),
                                notes = notes.trim(),
                            )
                        )
                    },
                    enabled = canSave,
                    modifier = Modifier.testTag("new-contact-save"),
                ) {
                    Text("Save")
                }
            }
        }
    }
}

private fun readPickedContactInput(
    context: Context,
    contactUri: Uri,
): Result<ContactImportInput> = runCatching {
    val resolver = context.contentResolver
    val resources = context.resources

    var displayName: String? = null
    resolver.query(
        contactUri,
        arrayOf(ContactsContract.Contacts.DISPLAY_NAME_PRIMARY),
        null,
        null,
        null,
    )?.use { cursor ->
        if (cursor.moveToFirst()) {
            val idx = cursor.getColumnIndex(ContactsContract.Contacts.DISPLAY_NAME_PRIMARY)
            if (idx >= 0) {
                displayName = cursor.getString(idx)
            }
        }
    }

    var givenName: String? = null
    var familyName: String? = null
    var nickname: String? = null
    var organizationName: String? = null
    var jobTitle: String? = null
    val phones = mutableListOf<LabeledContactValue>()
    val emails = mutableListOf<LabeledContactValue>()
    val addresses = mutableListOf<LabeledPostalAddress>()
    val urls = mutableListOf<LabeledContactValue>()

    val entityUri = Uri.withAppendedPath(contactUri, ContactsContract.Contacts.Entity.CONTENT_DIRECTORY)
    runCatching {
        resolver.query(entityUri, null, null, null, null)?.use { cursor ->
            val mimeIdx = cursor.getColumnIndex(ContactsContract.Contacts.Entity.MIMETYPE)
            if (mimeIdx < 0) return@use
            while (cursor.moveToNext()) {
                val mime = cursor.getString(mimeIdx) ?: continue
                when (mime) {
                    ContactsContract.CommonDataKinds.StructuredName.CONTENT_ITEM_TYPE -> {
                        if (givenName == null) {
                            givenName = cursor.stringOrNull(ContactsContract.CommonDataKinds.StructuredName.GIVEN_NAME)
                        }
                        if (familyName == null) {
                            familyName = cursor.stringOrNull(ContactsContract.CommonDataKinds.StructuredName.FAMILY_NAME)
                        }
                        if (displayName.isNullOrBlank()) {
                            displayName = cursor.stringOrNull(ContactsContract.CommonDataKinds.StructuredName.DISPLAY_NAME)
                        }
                    }

                    ContactsContract.CommonDataKinds.Nickname.CONTENT_ITEM_TYPE -> {
                        if (nickname == null) {
                            nickname = cursor.stringOrNull(ContactsContract.CommonDataKinds.Nickname.NAME)
                        }
                    }

                    ContactsContract.CommonDataKinds.Organization.CONTENT_ITEM_TYPE -> {
                        if (organizationName == null) {
                            organizationName = cursor.stringOrNull(ContactsContract.CommonDataKinds.Organization.COMPANY)
                        }
                        if (jobTitle == null) {
                            jobTitle = cursor.stringOrNull(ContactsContract.CommonDataKinds.Organization.TITLE)
                        }
                    }

                    ContactsContract.CommonDataKinds.Phone.CONTENT_ITEM_TYPE -> {
                        val number = cursor.stringOrNull(ContactsContract.CommonDataKinds.Phone.NUMBER)
                            ?: continue
                        val type = cursor.intOrDefault(
                            ContactsContract.CommonDataKinds.Phone.TYPE,
                            ContactsContract.CommonDataKinds.Phone.TYPE_OTHER,
                        )
                        val customLabel = cursor.stringOrNull(ContactsContract.CommonDataKinds.Phone.LABEL)
                        val label = ContactsContract.CommonDataKinds.Phone
                            .getTypeLabel(resources, type, customLabel)
                            ?.toString()
                        phones.add(LabeledContactValue(label = label, value = number))
                    }

                    ContactsContract.CommonDataKinds.Email.CONTENT_ITEM_TYPE -> {
                        val addr = cursor.stringOrNull(ContactsContract.CommonDataKinds.Email.ADDRESS)
                            ?: continue
                        val type = cursor.intOrDefault(
                            ContactsContract.CommonDataKinds.Email.TYPE,
                            ContactsContract.CommonDataKinds.Email.TYPE_OTHER,
                        )
                        val customLabel = cursor.stringOrNull(ContactsContract.CommonDataKinds.Email.LABEL)
                        val label = ContactsContract.CommonDataKinds.Email
                            .getTypeLabel(resources, type, customLabel)
                            ?.toString()
                        emails.add(LabeledContactValue(label = label, value = addr))
                    }

                    ContactsContract.CommonDataKinds.StructuredPostal.CONTENT_ITEM_TYPE -> {
                        val formatted = cursor.stringOrNull(
                            ContactsContract.CommonDataKinds.StructuredPostal.FORMATTED_ADDRESS
                        ) ?: continue
                        val type = cursor.intOrDefault(
                            ContactsContract.CommonDataKinds.StructuredPostal.TYPE,
                            ContactsContract.CommonDataKinds.StructuredPostal.TYPE_OTHER,
                        )
                        val customLabel = cursor.stringOrNull(
                            ContactsContract.CommonDataKinds.StructuredPostal.LABEL
                        )
                        val label = ContactsContract.CommonDataKinds.StructuredPostal
                            .getTypeLabel(resources, type, customLabel)
                            ?.toString()
                        addresses.add(LabeledPostalAddress(label = label, formattedAddress = formatted))
                    }

                    ContactsContract.CommonDataKinds.Website.CONTENT_ITEM_TYPE -> {
                        val url = cursor.stringOrNull(ContactsContract.CommonDataKinds.Website.URL)
                            ?: continue
                        urls.add(LabeledContactValue(label = "Website", value = url))
                    }
                }
            }
        }
    }

    ContactImportInput(
        displayName = displayName,
        givenName = givenName,
        familyName = familyName,
        nickname = nickname,
        organizationName = organizationName,
        jobTitle = jobTitle,
        phones = phones,
        emails = emails,
        addresses = addresses,
        urls = urls,
    )
}

private fun android.database.Cursor.stringOrNull(column: String): String? {
    val idx = getColumnIndex(column)
    if (idx < 0 || isNull(idx)) return null
    return getString(idx)?.trim()?.takeIf { it.isNotEmpty() }
}

private fun android.database.Cursor.intOrDefault(column: String, default: Int): Int {
    val idx = getColumnIndex(column)
    if (idx < 0 || isNull(idx)) return default
    return getInt(idx)
}

private fun groupContactsByInitial(
    contacts: List<WorkspaceEntrySummary>,
): List<ContactAlphaSection> {
    val sorted = contacts.sortedWith { lhs, rhs ->
        lhs.title.compareTo(rhs.title, ignoreCase = true)
    }
    val buckets = linkedMapOf<String, MutableList<WorkspaceEntrySummary>>()
    for (contact in sorted) {
        val trimmed = contact.title.trim()
        val key = if (trimmed.isNotEmpty() && trimmed[0].isLetter()) {
            val decomposed = Normalizer.normalize(trimmed.substring(0, 1), Normalizer.Form.NFD)
            val asciiBase = decomposed.firstOrNull { Character.isLetter(it) } ?: trimmed[0]
            asciiBase.uppercaseChar().toString()
        } else {
            "#"
        }
        buckets.getOrPut(key) { mutableListOf() }.add(contact)
    }
    return buckets.entries.map { ContactAlphaSection(letter = it.key, contacts = it.value) }
}

private fun contactInitials(name: String): String {
    val parts = name.trim().split(' ').filter { it.isNotEmpty() }
    if (parts.isEmpty()) return "?"
    if (parts.size == 1) return parts[0].take(2).uppercase(Locale.getDefault())
    return "${parts.first().first().uppercaseChar()}${parts.last().first().uppercaseChar()}"
}

private fun uniqueContactPath(
    name: String,
    directory: String,
    existingPaths: Set<String>,
): String {
    val lowerExisting = existingPaths.map { it.lowercase(Locale.ROOT) }.toSet()
    val slug = WorkspacePath.slugify(name.ifBlank { "contact" })
    val cleanDir = directory.trim('/')
    fun build(stem: String): String {
        val raw = if (cleanDir.isEmpty()) "$stem.md" else "$cleanDir/$stem.md"
        return WorkspacePath.normalize(raw) ?: raw
    }
    var candidate = build(slug)
    var suffix = 2
    while (candidate.lowercase(Locale.ROOT) in lowerExisting) {
        candidate = build("$slug-$suffix")
        suffix++
    }
    return candidate
}
