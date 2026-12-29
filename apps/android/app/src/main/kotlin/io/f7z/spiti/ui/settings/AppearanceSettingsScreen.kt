package io.f7z.spiti.ui.settings

import androidx.activity.compose.BackHandler
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.ExperimentalLayoutApi
import androidx.compose.foundation.layout.FlowRow
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.height
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.foundation.verticalScroll
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.ArrowBack
import androidx.compose.material.icons.filled.Check
import androidx.compose.material.icons.filled.ChevronRight
import androidx.compose.material.icons.filled.Folder
import androidx.compose.material.icons.filled.FormatSize
import androidx.compose.material.icons.filled.Group
import androidx.compose.material.icons.filled.TextFields
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.FilterChip
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Surface
import androidx.compose.material3.Switch
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.material3.rememberModalBottomSheetState
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.views.AppearanceSettings
import io.f7z.spiti.domain.views.FontSetting
import io.f7z.spiti.domain.views.FontSizeSetting
import io.f7z.spiti.domain.views.HeadingFontSetting
import io.f7z.spiti.domain.views.LayeredSettingsResolver
import io.f7z.spiti.domain.views.LocalSettingsDocument
import io.f7z.spiti.domain.views.SettingsNode
import io.f7z.spiti.domain.views.SettingsPathTarget
import io.f7z.spiti.domain.views.SettingsWriteScope
import io.f7z.spiti.domain.workspace.WorkspaceSidebarNode
import io.f7z.spiti.ui.theme.buildSpitiTypography
import java.util.Locale

private enum class FontTargetKind {
    BODY,
    HEADING,
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun AppearanceSettingsScreen(
    groupKey: String?,
    groupTitle: String,
    localSettings: LocalSettingsDocument,
    sharedPathSettings: Map<String, SettingsNode>,
    sidebarNodes: List<WorkspaceSidebarNode> = emptyList(),
    canEditShared: Boolean = true,
    onUpdateLocalSettings: (LocalSettingsDocument) -> Unit,
    onUpdateSharedPathSettings: (scopePath: String, node: SettingsNode?) -> Unit,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
) {
    var selectedPathTarget by remember { mutableStateOf<SettingsPathTarget?>(null) }
    var activeAppFontPicker by remember { mutableStateOf<FontTargetKind?>(null) }

    val effectiveGroupKey = groupKey ?: LocalSettingsDocument.LOCAL_GROUP_KEY

    BackHandler {
        when {
            activeAppFontPicker != null -> activeAppFontPicker = null
            selectedPathTarget != null -> selectedPathTarget = null
            else -> onBack()
        }
    }

    val currentTarget = selectedPathTarget
    if (currentTarget != null) {
        PathAppearanceScreen(
            groupKey = effectiveGroupKey,
            target = currentTarget,
            localSettings = localSettings,
            sharedPathSettings = sharedPathSettings,
            canEditShared = canEditShared,
            onUpdateLocalSettings = onUpdateLocalSettings,
            onUpdateSharedPathSettings = onUpdateSharedPathSettings,
            onBack = { selectedPathTarget = null },
            modifier = modifier,
        )
        return
    }

    val appBodyFont = localSettings.app.appearanceFont ?: FontSetting.Default
    val appHeadingFont = localSettings.app.appearanceHeadingFont ?: HeadingFontSetting.SameAsBody
    val appFontSize = localSettings.app.appearanceFontSize ?: FontSizeSetting.DEFAULT
    val appAppearance = AppearanceSettings(
        bodyFont = appBodyFont,
        headingFont = appHeadingFont,
        fontSize = appFontSize,
    )

    val groupRootTarget = remember(groupTitle) {
        SettingsPathTarget(
            scopePath = "/",
            isDirectory = true,
            displayTitle = if (groupTitle.isNotBlank()) "$groupTitle (/)" else "Group Root (/)",
        )
    }

    val pathTargets = remember(sidebarNodes, sharedPathSettings, localSettings, effectiveGroupKey) {
        collectAppearanceTargets(
            sidebarNodes = sidebarNodes,
            shared = sharedPathSettings,
            local = localSettings,
            groupKey = effectiveGroupKey,
        )
    }

    Scaffold(
        modifier = modifier.testTag("appearance-settings-screen"),
        topBar = {
            TopAppBar(
                title = { Text("Appearance") },
                navigationIcon = {
                    IconButton(
                        onClick = onBack,
                        modifier = Modifier.testTag("appearance-back-button"),
                    ) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
            )
        },
    ) { innerPadding ->
        Column(
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .verticalScroll(rememberScrollState())
                .padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(14.dp),
        ) {
            Text(
                text = "App Default",
                style = MaterialTheme.typography.titleSmall,
                color = MaterialTheme.colorScheme.primary,
                fontWeight = FontWeight.SemiBold,
            )

            Card(
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(vertical = 4.dp)) {
                    AppearanceRow(
                        label = "Body Font",
                        value = appBodyFont.displayName,
                        onClick = { activeAppFontPicker = FontTargetKind.BODY },
                        testTag = "appearance-app-font-row",
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    AppearanceRow(
                        label = "Heading Font",
                        value = appHeadingFont.displayName,
                        onClick = { activeAppFontPicker = FontTargetKind.HEADING },
                        testTag = "appearance-app-heading-font-row",
                    )
                    HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                    FontSizeSelectorRow(
                        selected = appFontSize,
                        onSelect = { size ->
                            onUpdateLocalSettings(LayeredSettingsResolver.setAppFontSize(size, localSettings))
                        },
                        testTagPrefix = "appearance-app-size",
                    )
                }
            }

            AppearancePreviewCard(
                appearance = appAppearance,
                subtitle = "Stored in local-settings.json on this device",
            )

            Text(
                text = "Group & Folder Overrides",
                style = MaterialTheme.typography.titleSmall,
                color = MaterialTheme.colorScheme.primary,
                fontWeight = FontWeight.SemiBold,
            )

            Card(
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Column(modifier = Modifier.padding(vertical = 4.dp)) {
                    val rootResolved = LayeredSettingsResolver.resolveAppearance(
                        groupKey = effectiveGroupKey,
                        path = "/",
                        local = localSettings,
                        shared = sharedPathSettings,
                    )
                    OverrideTargetRow(
                        title = groupRootTarget.displayTitle,
                        summary = "${rootResolved.effective.bodyFont.displayName} · ${rootResolved.effective.fontSize.displayName}",
                        isGroupRoot = true,
                        hasOverride = rootResolved.bodyFont.explicitShared != null ||
                            rootResolved.bodyFont.explicitPersonal != null ||
                            rootResolved.headingFont.explicitShared != null ||
                            rootResolved.headingFont.explicitPersonal != null ||
                            rootResolved.fontSize.explicitShared != null ||
                            rootResolved.fontSize.explicitPersonal != null,
                        onClick = { selectedPathTarget = groupRootTarget },
                        testTag = "appearance-override-group-root",
                    )

                    pathTargets.forEach { target ->
                        val resolved = LayeredSettingsResolver.resolveAppearance(
                            groupKey = effectiveGroupKey,
                            path = target.scopePath,
                            local = localSettings,
                            shared = sharedPathSettings,
                        )
                        val hasExplicit = resolved.bodyFont.explicitShared != null ||
                            resolved.bodyFont.explicitPersonal != null ||
                            resolved.headingFont.explicitShared != null ||
                            resolved.headingFont.explicitPersonal != null ||
                            resolved.fontSize.explicitShared != null ||
                            resolved.fontSize.explicitPersonal != null
                        HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                        OverrideTargetRow(
                            title = target.displayTitle,
                            summary = "${resolved.effective.bodyFont.displayName} · ${resolved.effective.fontSize.displayName}",
                            isGroupRoot = false,
                            hasOverride = hasExplicit,
                            onClick = { selectedPathTarget = target },
                            testTag = "appearance-override-${target.scopePath}",
                        )
                    }
                }
            }
        }
    }

    when (activeAppFontPicker) {
        FontTargetKind.BODY -> {
            FontChoiceDialog(
                title = "App Body Font",
                current = appBodyFont,
                includeSameAsBody = false,
                onSelectBody = { picked ->
                    onUpdateLocalSettings(LayeredSettingsResolver.setAppFont(picked, localSettings))
                    activeAppFontPicker = null
                },
                onDismiss = { activeAppFontPicker = null },
            )
        }
        FontTargetKind.HEADING -> {
            HeadingFontChoiceDialog(
                title = "App Heading Font",
                current = appHeadingFont,
                onSelectHeading = { picked ->
                    onUpdateLocalSettings(LayeredSettingsResolver.setAppHeadingFont(picked, localSettings))
                    activeAppFontPicker = null
                },
                onDismiss = { activeAppFontPicker = null },
            )
        }
        null -> {}
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PathAppearanceSheet(
    groupKey: String,
    target: SettingsPathTarget,
    localSettings: LocalSettingsDocument,
    sharedPathSettings: Map<String, SettingsNode>,
    canEditShared: Boolean = true,
    defaultScope: SettingsWriteScope = SettingsWriteScope.EVERYONE_IN_GROUP,
    onUpdateLocalSettings: (LocalSettingsDocument) -> Unit,
    onUpdateSharedPathSettings: (scopePath: String, node: SettingsNode?) -> Unit,
    onDismiss: () -> Unit,
) {
    val sheetState = rememberModalBottomSheetState(skipPartiallyExpanded = true)
    ModalBottomSheet(
        onDismissRequest = onDismiss,
        sheetState = sheetState,
    ) {
        PathAppearanceBody(
            groupKey = groupKey,
            target = target,
            localSettings = localSettings,
            sharedPathSettings = sharedPathSettings,
            canEditShared = canEditShared,
            defaultScope = defaultScope,
            onUpdateLocalSettings = onUpdateLocalSettings,
            onUpdateSharedPathSettings = onUpdateSharedPathSettings,
            onClose = onDismiss,
            modifier = Modifier
                .fillMaxWidth()
                .heightIn(max = 640.dp)
                .padding(horizontal = 16.dp, vertical = 8.dp),
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun PathAppearanceScreen(
    groupKey: String,
    target: SettingsPathTarget,
    localSettings: LocalSettingsDocument,
    sharedPathSettings: Map<String, SettingsNode>,
    canEditShared: Boolean = true,
    defaultScope: SettingsWriteScope = SettingsWriteScope.EVERYONE_IN_GROUP,
    onUpdateLocalSettings: (LocalSettingsDocument) -> Unit,
    onUpdateSharedPathSettings: (scopePath: String, node: SettingsNode?) -> Unit,
    onBack: () -> Unit,
    modifier: Modifier = Modifier,
) {
    Scaffold(
        modifier = modifier.testTag("path-appearance-screen"),
        topBar = {
            TopAppBar(
                title = {
                    Column {
                        Text("Path Appearance", maxLines = 1, overflow = TextOverflow.Ellipsis)
                        Text(
                            text = target.displayTitle,
                            style = MaterialTheme.typography.labelSmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    }
                },
                navigationIcon = {
                    IconButton(
                        onClick = onBack,
                        modifier = Modifier.testTag("path-appearance-back-button"),
                    ) {
                        Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                    }
                },
            )
        },
    ) { innerPadding ->
        PathAppearanceBody(
            groupKey = groupKey,
            target = target,
            localSettings = localSettings,
            sharedPathSettings = sharedPathSettings,
            canEditShared = canEditShared,
            defaultScope = defaultScope,
            onUpdateLocalSettings = onUpdateLocalSettings,
            onUpdateSharedPathSettings = onUpdateSharedPathSettings,
            onClose = null,
            modifier = Modifier
                .fillMaxSize()
                .padding(innerPadding)
                .padding(16.dp),
        )
    }
}

@Composable
private fun PathAppearanceBody(
    groupKey: String,
    target: SettingsPathTarget,
    localSettings: LocalSettingsDocument,
    sharedPathSettings: Map<String, SettingsNode>,
    canEditShared: Boolean,
    defaultScope: SettingsWriteScope,
    onUpdateLocalSettings: (LocalSettingsDocument) -> Unit,
    onUpdateSharedPathSettings: (scopePath: String, node: SettingsNode?) -> Unit,
    onClose: (() -> Unit)?,
    modifier: Modifier = Modifier,
) {
    var onlyForMe by remember(target.scopePath, defaultScope, canEditShared) {
        mutableStateOf(!canEditShared || defaultScope == SettingsWriteScope.ONLY_FOR_ME)
    }
    var activePicker by remember { mutableStateOf<FontTargetKind?>(null) }

    val activeScope = if (!canEditShared || onlyForMe) {
        SettingsWriteScope.ONLY_FOR_ME
    } else {
        SettingsWriteScope.EVERYONE_IN_GROUP
    }

    val resolved = remember(groupKey, target.scopePath, localSettings, sharedPathSettings) {
        LayeredSettingsResolver.resolveAppearance(
            groupKey = groupKey,
            path = target.scopePath,
            local = localSettings,
            shared = sharedPathSettings,
        )
    }

    val selectedBody = when (activeScope) {
        SettingsWriteScope.EVERYONE_IN_GROUP -> resolved.bodyFont.explicitShared ?: resolved.bodyFont.inheritedForShared
        SettingsWriteScope.ONLY_FOR_ME -> resolved.bodyFont.explicitPersonal ?: resolved.bodyFont.inheritedForPersonal
    }
    val selectedHeading = when (activeScope) {
        SettingsWriteScope.EVERYONE_IN_GROUP -> resolved.headingFont.explicitShared ?: resolved.headingFont.inheritedForShared
        SettingsWriteScope.ONLY_FOR_ME -> resolved.headingFont.explicitPersonal ?: resolved.headingFont.inheritedForPersonal
    }
    val selectedSize = when (activeScope) {
        SettingsWriteScope.EVERYONE_IN_GROUP -> resolved.fontSize.explicitShared ?: resolved.fontSize.inheritedForShared
        SettingsWriteScope.ONLY_FOR_ME -> resolved.fontSize.explicitPersonal ?: resolved.fontSize.inheritedForPersonal
    }

    val previewAppearance = AppearanceSettings(
        bodyFont = selectedBody,
        headingFont = selectedHeading,
        fontSize = selectedSize,
    )

    Column(
        modifier = modifier
            .verticalScroll(rememberScrollState()),
        verticalArrangement = Arrangement.spacedBy(14.dp),
    ) {
        if (canEditShared) {
            Card(
                colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
                modifier = Modifier.fillMaxWidth(),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(horizontal = 16.dp, vertical = 10.dp),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.SpaceBetween,
                ) {
                    Column(modifier = Modifier.weight(1f)) {
                        Text("Change only for me", style = MaterialTheme.typography.bodyLarge)
                        Text(
                            text = if (onlyForMe) {
                                "Saved privately in local-settings.json"
                            } else {
                                "Shared with everyone via .settings.json"
                            },
                            style = MaterialTheme.typography.bodySmall,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                    Switch(
                        checked = onlyForMe,
                        onCheckedChange = { onlyForMe = it },
                        modifier = Modifier.testTag("path-appearance-scope-toggle"),
                    )
                }
            }
        }

        Card(
            colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
            modifier = Modifier.fillMaxWidth(),
        ) {
            Column(modifier = Modifier.padding(vertical = 4.dp)) {
                AppearanceRow(
                    label = "Body Font",
                    value = selectedBody.displayName,
                    supporting = "Effective source: ${resolved.bodyFont.source.description}",
                    onClick = { activePicker = FontTargetKind.BODY },
                    testTag = "path-appearance-font-row",
                )
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                AppearanceRow(
                    label = "Heading Font",
                    value = selectedHeading.displayName,
                    supporting = "Effective source: ${resolved.headingFont.source.description}",
                    onClick = { activePicker = FontTargetKind.HEADING },
                    testTag = "path-appearance-heading-font-row",
                )
                HorizontalDivider(color = MaterialTheme.colorScheme.outlineVariant)
                FontSizeSelectorRow(
                    selected = selectedSize,
                    supporting = "Effective source: ${resolved.fontSize.source.description}",
                    onSelect = { size ->
                        if (activeScope == SettingsWriteScope.ONLY_FOR_ME) {
                            onUpdateLocalSettings(
                                LayeredSettingsResolver.setPersonalPathFontSize(
                                    size = size,
                                    groupKey = groupKey,
                                    path = target.scopePath,
                                    local = localSettings,
                                    shared = sharedPathSettings,
                                )
                            )
                        } else {
                            val (dirPath, node) = LayeredSettingsResolver.updatedSharedDirectoryNodeForFontSize(
                                size = size,
                                target = target,
                                shared = sharedPathSettings,
                            )
                            onUpdateSharedPathSettings(dirPath, node)
                        }
                    },
                    testTagPrefix = "path-appearance-size",
                )
            }
        }

        AppearancePreviewCard(
            appearance = previewAppearance,
            subtitle = "Scope: ${activeScope.title} · ${target.scopePath}",
        )

        val hasPersonalOverride = resolved.bodyFont.explicitPersonal != null ||
            resolved.headingFont.explicitPersonal != null ||
            resolved.fontSize.explicitPersonal != null
        val hasSharedOverride = resolved.bodyFont.explicitShared != null ||
            resolved.headingFont.explicitShared != null ||
            resolved.fontSize.explicitShared != null

        if ((activeScope == SettingsWriteScope.ONLY_FOR_ME && hasPersonalOverride) ||
            (activeScope == SettingsWriteScope.EVERYONE_IN_GROUP && hasSharedOverride)
        ) {
            TextButton(
                onClick = {
                    if (activeScope == SettingsWriteScope.ONLY_FOR_ME) {
                        var nextLocal = LayeredSettingsResolver.setPersonalPathFont(
                            resolved.bodyFont.inheritedForPersonal, groupKey, target.scopePath, localSettings, sharedPathSettings,
                        )
                        nextLocal = LayeredSettingsResolver.setPersonalPathHeadingFont(
                            resolved.headingFont.inheritedForPersonal, groupKey, target.scopePath, nextLocal, sharedPathSettings,
                        )
                        nextLocal = LayeredSettingsResolver.setPersonalPathFontSize(
                            resolved.fontSize.inheritedForPersonal, groupKey, target.scopePath, nextLocal, sharedPathSettings,
                        )
                        onUpdateLocalSettings(nextLocal)
                    } else {
                        val (k1, n1) = LayeredSettingsResolver.updatedSharedDirectoryNodeForFont(
                            resolved.bodyFont.inheritedForShared, target, sharedPathSettings,
                        )
                        val afterFont = if (n1 == null) sharedPathSettings - k1 else sharedPathSettings + (k1 to n1)
                        val (k2, n2) = LayeredSettingsResolver.updatedSharedDirectoryNodeForHeadingFont(
                            resolved.headingFont.inheritedForShared, target, afterFont,
                        )
                        val afterHeading = if (n2 == null) afterFont - k2 else afterFont + (k2 to n2)
                        val (_, n3) = LayeredSettingsResolver.updatedSharedDirectoryNodeForFontSize(
                            resolved.fontSize.inheritedForShared, target, afterHeading,
                        )
                        onUpdateSharedPathSettings(k1, n3)
                    }
                },
                modifier = Modifier.testTag("path-appearance-reset"),
            ) {
                Text("Reset Override to Inherited")
            }
        }

        if (onClose != null) {
            Row(modifier = Modifier.fillMaxWidth(), horizontalArrangement = Arrangement.End) {
                TextButton(onClick = onClose) {
                    Text("Done")
                }
            }
        }
    }

    when (activePicker) {
        FontTargetKind.BODY -> {
            FontChoiceDialog(
                title = "Body Font (${activeScope.title})",
                current = selectedBody,
                includeSameAsBody = false,
                onSelectBody = { picked ->
                    if (activeScope == SettingsWriteScope.ONLY_FOR_ME) {
                        onUpdateLocalSettings(
                            LayeredSettingsResolver.setPersonalPathFont(
                                font = picked,
                                groupKey = groupKey,
                                path = target.scopePath,
                                local = localSettings,
                                shared = sharedPathSettings,
                            )
                        )
                    } else {
                        val (dirPath, node) = LayeredSettingsResolver.updatedSharedDirectoryNodeForFont(
                            font = picked,
                            target = target,
                            shared = sharedPathSettings,
                        )
                        onUpdateSharedPathSettings(dirPath, node)
                    }
                    activePicker = null
                },
                onDismiss = { activePicker = null },
            )
        }
        FontTargetKind.HEADING -> {
            HeadingFontChoiceDialog(
                title = "Heading Font (${activeScope.title})",
                current = selectedHeading,
                onSelectHeading = { picked ->
                    if (activeScope == SettingsWriteScope.ONLY_FOR_ME) {
                        onUpdateLocalSettings(
                            LayeredSettingsResolver.setPersonalPathHeadingFont(
                                font = picked,
                                groupKey = groupKey,
                                path = target.scopePath,
                                local = localSettings,
                                shared = sharedPathSettings,
                            )
                        )
                    } else {
                        val (dirPath, node) = LayeredSettingsResolver.updatedSharedDirectoryNodeForHeadingFont(
                            font = picked,
                            target = target,
                            shared = sharedPathSettings,
                        )
                        onUpdateSharedPathSettings(dirPath, node)
                    }
                    activePicker = null
                },
                onDismiss = { activePicker = null },
            )
        }
        null -> {}
    }
}

@Composable
private fun AppearanceRow(
    label: String,
    value: String,
    supporting: String? = null,
    onClick: () -> Unit,
    testTag: String,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 12.dp)
            .testTag(testTag),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(
            imageVector = Icons.Default.TextFields,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.primary,
            modifier = Modifier.size(20.dp),
        )
        Column(modifier = Modifier.weight(1f), verticalArrangement = Arrangement.spacedBy(2.dp)) {
            Text(text = label, style = MaterialTheme.typography.bodyLarge)
            if (!supporting.isNullOrEmpty()) {
                Text(
                    text = supporting,
                    style = MaterialTheme.typography.labelSmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
        Text(
            text = value,
            style = MaterialTheme.typography.bodyMedium,
            color = MaterialTheme.colorScheme.onSurfaceVariant,
        )
        Icon(
            imageVector = Icons.Default.ChevronRight,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@OptIn(ExperimentalLayoutApi::class)
@Composable
private fun FontSizeSelectorRow(
    selected: FontSizeSetting,
    supporting: String? = null,
    onSelect: (FontSizeSetting) -> Unit,
    testTagPrefix: String,
) {
    Column(
        modifier = Modifier
            .fillMaxWidth()
            .padding(horizontal = 16.dp, vertical = 12.dp),
        verticalArrangement = Arrangement.spacedBy(8.dp),
    ) {
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            Icon(
                imageVector = Icons.Default.FormatSize,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.primary,
                modifier = Modifier.size(20.dp),
            )
            Column {
                Text("Font Size", style = MaterialTheme.typography.bodyLarge)
                if (!supporting.isNullOrEmpty()) {
                    Text(
                        text = supporting,
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                    )
                }
            }
        }
        FlowRow(
            horizontalArrangement = Arrangement.spacedBy(6.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            FontSizeSetting.entries.forEach { size ->
                FilterChip(
                    selected = selected == size,
                    onClick = { onSelect(size) },
                    label = { Text(size.displayName) },
                    modifier = Modifier.testTag("$testTagPrefix-${size.rawValue}"),
                )
            }
        }
    }
}

@Composable
private fun AppearancePreviewCard(
    appearance: AppearanceSettings,
    subtitle: String,
) {
    val previewTypography = remember(appearance) { buildSpitiTypography(appearance) }
    Card(
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        modifier = Modifier
            .fillMaxWidth()
            .testTag("appearance-preview-card"),
    ) {
        Column(
            modifier = Modifier.padding(16.dp),
            verticalArrangement = Arrangement.spacedBy(6.dp),
        ) {
            Text(
                text = "Preview",
                style = MaterialTheme.typography.labelMedium,
                color = MaterialTheme.colorScheme.primary,
            )
            Text(
                text = "Weekend Grocery List",
                style = previewTypography.headlineMedium,
            )
            Text(
                text = "Olive oil, sourdough bread, and fresh lemons from the corner market.",
                style = previewTypography.bodyLarge,
            )
            Spacer(modifier = Modifier.height(2.dp))
            Text(
                text = subtitle,
                style = MaterialTheme.typography.labelSmall,
                color = MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
    }
}

@Composable
private fun OverrideTargetRow(
    title: String,
    summary: String,
    isGroupRoot: Boolean,
    hasOverride: Boolean,
    onClick: () -> Unit,
    testTag: String,
) {
    Row(
        modifier = Modifier
            .fillMaxWidth()
            .clickable(onClick = onClick)
            .padding(horizontal = 16.dp, vertical = 12.dp)
            .testTag(testTag),
        verticalAlignment = Alignment.CenterVertically,
        horizontalArrangement = Arrangement.spacedBy(10.dp),
    ) {
        Icon(
            imageVector = if (isGroupRoot) Icons.Default.Group else Icons.Default.Folder,
            contentDescription = null,
            tint = if (hasOverride) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
            modifier = Modifier.size(20.dp),
        )
        Column(modifier = Modifier.weight(1f)) {
            Text(text = title, style = MaterialTheme.typography.bodyLarge, maxLines = 1, overflow = TextOverflow.Ellipsis)
            Text(
                text = if (hasOverride) "$summary · Override active" else summary,
                style = MaterialTheme.typography.labelSmall,
                color = if (hasOverride) MaterialTheme.colorScheme.primary else MaterialTheme.colorScheme.onSurfaceVariant,
            )
        }
        Icon(
            imageVector = Icons.Default.ChevronRight,
            contentDescription = null,
            tint = MaterialTheme.colorScheme.onSurfaceVariant,
        )
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun FontChoiceDialog(
    title: String,
    current: FontSetting,
    includeSameAsBody: Boolean,
    onSelectBody: (FontSetting) -> Unit,
    onDismiss: () -> Unit,
) {
    var customFamily by remember(current) {
        mutableStateOf((current as? FontSetting.Custom)?.family ?: "")
    }
    BackHandler(onBack = onDismiss)
    Surface(
        color = MaterialTheme.colorScheme.background,
        modifier = Modifier.fillMaxSize(),
    ) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    navigationIcon = {
                        IconButton(onClick = onDismiss) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                        }
                    },
                )
            },
        ) { innerPadding ->
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 20.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                FontSetting.presets.forEach { preset ->
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(8.dp))
                            .clickable { onSelectBody(preset) }
                            .padding(vertical = 8.dp, horizontal = 4.dp)
                            .testTag("font-option-${preset.rawValue}"),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        RadioButton(selected = current == preset, onClick = { onSelectBody(preset) })
                        Text(preset.displayName, style = MaterialTheme.typography.bodyLarge)
                    }
                }
                HorizontalDivider()
                OutlinedTextField(
                    value = customFamily,
                    onValueChange = { customFamily = it },
                    label = { Text("Custom font family") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(top = 4.dp, bottom = 12.dp),
                    horizontalArrangement = Arrangement.End,
                ) {
                    TextButton(onClick = onDismiss) {
                        Text("Cancel")
                    }
                    val parsed = FontSetting.parse(customFamily)
                    TextButton(
                        enabled = parsed != null,
                        onClick = { parsed?.let(onSelectBody) },
                    ) {
                        Text("Use Custom")
                    }
                }
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
private fun HeadingFontChoiceDialog(
    title: String,
    current: HeadingFontSetting,
    onSelectHeading: (HeadingFontSetting) -> Unit,
    onDismiss: () -> Unit,
) {
    var customFamily by remember(current) {
        mutableStateOf(((current as? HeadingFontSetting.Font)?.setting as? FontSetting.Custom)?.family ?: "")
    }
    BackHandler(onBack = onDismiss)
    Surface(
        color = MaterialTheme.colorScheme.background,
        modifier = Modifier.fillMaxSize(),
    ) {
        Scaffold(
            topBar = {
                TopAppBar(
                    title = { Text(title, maxLines = 1, overflow = TextOverflow.Ellipsis) },
                    navigationIcon = {
                        IconButton(onClick = onDismiss) {
                            Icon(Icons.AutoMirrored.Filled.ArrowBack, contentDescription = "Back")
                        }
                    },
                )
            },
        ) { innerPadding ->
            Column(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding)
                    .verticalScroll(rememberScrollState())
                    .padding(horizontal = 20.dp, vertical = 12.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .clip(RoundedCornerShape(8.dp))
                        .clickable { onSelectHeading(HeadingFontSetting.SameAsBody) }
                        .padding(vertical = 8.dp, horizontal = 4.dp)
                        .testTag("heading-font-option-body"),
                    verticalAlignment = Alignment.CenterVertically,
                    horizontalArrangement = Arrangement.spacedBy(8.dp),
                ) {
                    RadioButton(
                        selected = current == HeadingFontSetting.SameAsBody,
                        onClick = { onSelectHeading(HeadingFontSetting.SameAsBody) },
                    )
                    Text("Same as Body", style = MaterialTheme.typography.bodyLarge)
                }
                FontSetting.presets.forEach { preset ->
                    val wrapped = HeadingFontSetting.Font(preset)
                    Row(
                        modifier = Modifier
                            .fillMaxWidth()
                            .clip(RoundedCornerShape(8.dp))
                            .clickable { onSelectHeading(wrapped) }
                            .padding(vertical = 8.dp, horizontal = 4.dp)
                            .testTag("heading-font-option-${preset.rawValue}"),
                        verticalAlignment = Alignment.CenterVertically,
                        horizontalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        RadioButton(selected = current == wrapped, onClick = { onSelectHeading(wrapped) })
                        Text(preset.displayName, style = MaterialTheme.typography.bodyLarge)
                    }
                }
                HorizontalDivider()
                OutlinedTextField(
                    value = customFamily,
                    onValueChange = { customFamily = it },
                    label = { Text("Custom heading font family") },
                    singleLine = true,
                    modifier = Modifier.fillMaxWidth(),
                )
                Row(
                    modifier = Modifier
                        .fillMaxWidth()
                        .padding(top = 4.dp, bottom = 12.dp),
                    horizontalArrangement = Arrangement.End,
                ) {
                    TextButton(onClick = onDismiss) {
                        Text("Cancel")
                    }
                    val parsed = HeadingFontSetting.parse(customFamily)
                    TextButton(
                        enabled = parsed != null && parsed != HeadingFontSetting.SameAsBody,
                        onClick = { parsed?.let(onSelectHeading) },
                    ) {
                        Text("Use Custom")
                    }
                }
            }
        }
    }
}

private fun collectAppearanceTargets(
    sidebarNodes: List<WorkspaceSidebarNode>,
    shared: Map<String, SettingsNode>,
    local: LocalSettingsDocument,
    groupKey: String,
): List<SettingsPathTarget> {
    val byNormalizedPath = linkedMapOf<String, SettingsPathTarget>()

    fun walk(nodes: List<WorkspaceSidebarNode>) {
        for (node in nodes) {
            val target = LayeredSettingsResolver.target(
                node.notePath,
                node.title,
                isDirectory = node.isDirectory || !node.children.isNullOrEmpty(),
            )
            val norm = target.scopePath.lowercase(Locale.ROOT)
            if (norm != "/" && norm !in byNormalizedPath) {
                byNormalizedPath[norm] = target
            }
            node.children?.let(::walk)
        }
    }
    walk(sidebarNodes)

    for (rawDir in shared.keys) {
        val norm = LayeredSettingsResolver.normalizePath(rawDir)
        if (norm != "/" && norm.lowercase(Locale.ROOT) !in byNormalizedPath) {
            byNormalizedPath[norm.lowercase(Locale.ROOT)] = SettingsPathTarget(
                scopePath = norm,
                isDirectory = true,
                displayTitle = norm,
            )
        }
    }

    for (rawPath in local.groupPaths[groupKey].orEmpty().keys) {
        val norm = LayeredSettingsResolver.normalizePath(rawPath)
        if (norm != "/" && norm.lowercase(Locale.ROOT) !in byNormalizedPath) {
            byNormalizedPath[norm.lowercase(Locale.ROOT)] = SettingsPathTarget(
                scopePath = norm,
                isDirectory = true,
                displayTitle = norm,
            )
        }
    }

    return byNormalizedPath.values.toList()
}
