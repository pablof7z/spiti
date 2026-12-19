package io.f7z.spiti.ui.commands

import android.content.Context
import android.view.KeyEvent
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.rememberScrollState
import androidx.compose.foundation.verticalScroll
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.ListItem
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.setValue
import androidx.compose.ui.Modifier
import androidx.compose.ui.focus.FocusRequester
import androidx.compose.ui.focus.focusRequester
import androidx.compose.ui.input.key.Key
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.key
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp
import io.f7z.spiti.domain.views.ResolvedQuickAction
import io.f7z.spiti.pluginkit.SpitiLocalStore
import java.util.Locale
import kotlinx.serialization.Serializable
import kotlinx.serialization.json.Json

@Serializable
data class WorkspaceShortcut(val keyCode: Int, val modifiers: Int) {
    val label: String
        get() = buildList {
            if (modifiers and KeyEvent.META_CTRL_ON != 0) add("Ctrl")
            if (modifiers and KeyEvent.META_META_ON != 0) add("Meta")
            if (modifiers and KeyEvent.META_ALT_ON != 0) add("Alt")
            if (modifiers and KeyEvent.META_SHIFT_ON != 0) add("Shift")
            add(KeyEvent.keyCodeToString(keyCode).removePrefix("KEYCODE_").replace('_', ' '))
        }.joinToString("+")

    companion object {
        const val MODIFIER_MASK = KeyEvent.META_CTRL_ON or KeyEvent.META_META_ON or KeyEvent.META_ALT_ON or KeyEvent.META_SHIFT_ON

        fun from(event: KeyEvent): WorkspaceShortcut? {
            val keyCode = event.keyCode
            if (KeyEvent.isModifierKey(keyCode) || keyCode == KeyEvent.KEYCODE_UNKNOWN) return null
            val modifiers = KeyEvent.normalizeMetaState(event.metaState) and MODIFIER_MASK
            if (modifiers == 0 && keyCode !in KeyEvent.KEYCODE_F1..KeyEvent.KEYCODE_F12) return null
            return WorkspaceShortcut(keyCode, modifiers)
        }
    }
}

/** Command identifiers shared with the Apple launcher. Plugin commands use the host's canonical ID. */
internal object WorkspaceCommandID {
    const val NEW_NOTE = "workspace.new-note"
    const val NEW_NOTE_ROOT = "workspace.new-note-root"
    const val SAVE_NOTE = "note.save"
    const val TOGGLE_PIN = "toggle-pin-note"
    const val DELETE_NOTE = "delete-note"
    const val PAGE_SETTINGS = "page-settings"
    const val NOTE_HISTORY = "note-history"
    const val COPY_MARKDOWN = "copy-markdown"
    const val COPY_RELATIVE_PATH = "copy-relative-path"
    const val COPY_WIKILINK = "copy-wikilink"
    const val COPY_SPITI_LINK = "copy-spiti-link"
    const val LAUNCHER = "launcher.open"
    const val SEARCH = "workspace.search"
    const val HOME = "navigation.home"
    const val BACK = "navigation.back"
    const val FORWARD = "navigation.forward"
    const val SETTINGS = "app.settings"

    fun switchGroup(groupId: String): String = "switch-group-$groupId"
}

@Serializable
sealed interface LauncherTarget {
    val historyId: String
        get() = when (this) {
            Open -> WorkspaceCommandID.LAUNCHER
            is Command -> id
            is Path -> "path:$logicalPath"
            is QuickAction -> "qa:$definedAtScopePath::$actionId@$anchorScopePath"
            is Preset -> "preset:$id"
        }

    @Serializable
    data object Open : LauncherTarget

    @Serializable
    data class Command(val id: String) : LauncherTarget

    @Serializable
    data class Path(val logicalPath: String) : LauncherTarget

    @Serializable
    data class QuickAction(
        val definedAtScopePath: String,
        val actionId: String,
        val anchorScopePath: String,
    ) : LauncherTarget

    @Serializable
    data class Preset(val id: String) : LauncherTarget

    companion object {
        fun quickAction(resolved: ResolvedQuickAction): QuickAction = QuickAction(
            definedAtScopePath = resolved.definedAt.lowercase(Locale.ROOT),
            actionId = resolved.action.id.trim().lowercase(Locale.ROOT),
            anchorScopePath = resolved.anchor.lowercase(Locale.ROOT),
        )
    }
}

@Serializable
enum class LauncherMode(val label: String) {
    QUICK_OPEN("Quick Open"), SEARCH("Search"), COMMANDS("Commands"),
}

@Serializable
data class LauncherPreset(
    val id: String,
    val name: String,
    val mode: LauncherMode,
    val query: String,
    val scopePath: String?,
)

@Serializable
data class WorkspaceShortcutBinding(
    val shortcut: WorkspaceShortcut,
    val target: LauncherTarget,
    val label: String,
)

@Serializable
data class WorkspaceKeymap(
    val opener: WorkspaceShortcut? = null,
    val bindings: List<WorkspaceShortcutBinding> = emptyList(),
    val presets: List<LauncherPreset> = emptyList(),
) {
    val openerLabel: String get() = (opener ?: defaultOpener).label

    fun bindingFor(target: LauncherTarget): WorkspaceShortcutBinding? =
        bindings.firstOrNull { it.target == target }

    fun targetFor(shortcut: WorkspaceShortcut): LauncherTarget? =
        if (opensLauncher(shortcut)) LauncherTarget.Open
        else bindings.firstOrNull { it.shortcut == shortcut }?.target

    fun assigning(binding: WorkspaceShortcutBinding): WorkspaceKeymap? {
        val existing = targetFor(binding.shortcut)
        if (existing != null && existing != binding.target) return null
        if (binding.target != LauncherTarget.Open &&
            (binding.shortcut == defaultOpener || binding.shortcut == metaOpener)
        ) return null
        if (binding.target == LauncherTarget.Open) return copy(opener = binding.shortcut)
        return copy(bindings = bindings.filterNot { it.target == binding.target } + binding)
    }

    private fun opensLauncher(shortcut: WorkspaceShortcut): Boolean =
        if (opener != null) shortcut == opener else shortcut == defaultOpener || shortcut == metaOpener

    companion object {
        private val defaultOpener = WorkspaceShortcut(KeyEvent.KEYCODE_P, KeyEvent.META_CTRL_ON)
        private val metaOpener = WorkspaceShortcut(KeyEvent.KEYCODE_P, KeyEvent.META_META_ON)
    }
}

class WorkspaceHotkeys(private val localStore: SpitiLocalStore, context: Context) {
    private val json = Json { ignoreUnknownKeys = true }

    var keymap by mutableStateOf(load(context))
        private set

    private fun load(context: Context): WorkspaceKeymap {
        val stored = localStore.string(STORAGE_KEY)
        if (stored != null) {
            return runCatching { json.decodeFromString(WorkspaceKeymap.serializer(), stored) }
                .getOrDefault(WorkspaceKeymap())
        }
        val preferences = context.getSharedPreferences("workspace-hotkeys", Context.MODE_PRIVATE)
        val keyCode = preferences.getInt("palette-key", KeyEvent.KEYCODE_UNKNOWN)
        val opener = if (keyCode == KeyEvent.KEYCODE_UNKNOWN) null
        else WorkspaceShortcut(keyCode, preferences.getInt("palette-modifiers", 0))
        val migrated = WorkspaceKeymap(opener = opener)
        persist(migrated)
        return migrated
    }

    private fun persist(next: WorkspaceKeymap) {
        localStore.set(json.encodeToString(WorkspaceKeymap.serializer(), next), STORAGE_KEY)
    }

    private fun update(next: WorkspaceKeymap) {
        persist(next)
        keymap = next
    }

    fun handle(event: KeyEvent, onTarget: (LauncherTarget) -> Unit): Boolean {
        val chord = WorkspaceShortcut.from(event) ?: return false
        val target = keymap.targetFor(chord) ?: return false
        if (event.action == KeyEvent.ACTION_DOWN && event.repeatCount == 0) onTarget(target)
        return true
    }

    fun assign(shortcut: WorkspaceShortcut, target: LauncherTarget, label: String): String? {
        if (isReservedEditingShortcut(shortcut)) return "That shortcut is reserved for text editing."
        val next = keymap.assigning(WorkspaceShortcutBinding(shortcut, target, label))
            ?: return "That shortcut is already assigned."
        update(next)
        return null
    }

    fun remove(target: LauncherTarget) {
        val next = if (target == LauncherTarget.Open) keymap.copy(opener = null)
        else keymap.copy(bindings = keymap.bindings.filterNot { it.target == target })
        update(next)
    }

    fun savePreset(preset: LauncherPreset) = update(keymap.copy(presets = keymap.presets + preset))

    fun removePreset(id: String) = update(keymap.copy(
        presets = keymap.presets.filterNot { it.id == id },
        bindings = keymap.bindings.filterNot { it.target == LauncherTarget.Preset(id) },
    ))

    private fun isReservedEditingShortcut(shortcut: WorkspaceShortcut): Boolean {
        val editingModifier = shortcut.modifiers == KeyEvent.META_CTRL_ON ||
            shortcut.modifiers == KeyEvent.META_META_ON ||
            shortcut.modifiers == (KeyEvent.META_CTRL_ON or KeyEvent.META_SHIFT_ON) ||
            shortcut.modifiers == (KeyEvent.META_META_ON or KeyEvent.META_SHIFT_ON)
        return editingModifier && shortcut.keyCode in editingKeys
    }

    companion object {
        private const val STORAGE_KEY = "workspace.keymap.v1"
        private val editingKeys = setOf(
            KeyEvent.KEYCODE_A, KeyEvent.KEYCODE_C, KeyEvent.KEYCODE_V,
            KeyEvent.KEYCODE_X, KeyEvent.KEYCODE_Y, KeyEvent.KEYCODE_Z,
            KeyEvent.KEYCODE_LEFT_BRACKET, KeyEvent.KEYCODE_RIGHT_BRACKET,
        )
    }
}

data class ShortcutAssignment(val target: LauncherTarget, val label: String)
class LauncherShortcutRequest(val target: LauncherTarget)

@Composable
fun ShortcutRecorder(
    assignment: ShortcutAssignment,
    hotkeys: WorkspaceHotkeys,
    onDismiss: () -> Unit,
) {
    val focus = remember { FocusRequester() }
    var error by remember { mutableStateOf<String?>(null) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Shortcut for ${assignment.label}") },
        text = {
            Column {
                Box(
                    Modifier.fillMaxWidth().padding(12.dp).focusRequester(focus).onPreviewKeyEvent { event ->
                        if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent true
                        if (event.key == Key.Escape) {
                            onDismiss()
                            return@onPreviewKeyEvent true
                        }
                        val key = WorkspaceShortcut.from(event.nativeKeyEvent) ?: return@onPreviewKeyEvent true
                        if (event.nativeKeyEvent.repeatCount == 0) {
                            error = hotkeys.assign(key, assignment.target, assignment.label)
                            if (error == null) onDismiss()
                        }
                        true
                    }.focusable().testTag("hotkey-capture"),
                ) { Text("Press a modifier and a key, or a function key.") }
                error?.let { Text(it, modifier = Modifier.testTag("hotkey-conflict")) }
                LaunchedEffect(Unit) { focus.requestFocus() }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Cancel") } },
    )
}

@Composable
fun WorkspaceHotkeySettings(hotkeys: WorkspaceHotkeys, onDismiss: () -> Unit) {
    var assignment by remember { mutableStateOf<ShortcutAssignment?>(null) }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Keyboard shortcuts") },
        text = {
            Column(Modifier.heightIn(max = 400.dp).verticalScroll(rememberScrollState())) {
                ListItem(
                    headlineContent = { Text("Launcher") },
                    trailingContent = {
                        TextButton(onClick = { assignment = ShortcutAssignment(LauncherTarget.Open, "Launcher") }) {
                            Text(hotkeys.keymap.openerLabel)
                        }
                    },
                )
                hotkeys.keymap.bindings.forEach { binding ->
                    ListItem(
                        headlineContent = { Text(binding.label) },
                        supportingContent = {
                            TextButton(onClick = { assignment = ShortcutAssignment(binding.target, binding.label) }) {
                                Text(binding.shortcut.label)
                            }
                        },
                        trailingContent = {
                            TextButton(onClick = { hotkeys.remove(binding.target) }) { Text("Remove") }
                        },
                    )
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Done") } },
        dismissButton = {
            TextButton(onClick = { hotkeys.remove(LauncherTarget.Open) }) { Text("Reset launcher shortcut") }
        },
    )
    assignment?.let { active -> ShortcutRecorder(active, hotkeys) { assignment = null } }
}
