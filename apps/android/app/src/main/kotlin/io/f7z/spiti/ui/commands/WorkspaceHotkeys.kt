package io.f7z.spiti.ui.commands

import android.content.Context
import android.view.KeyEvent
import androidx.compose.foundation.focusable
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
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
import androidx.compose.ui.input.key.KeyEventType
import androidx.compose.ui.input.key.onPreviewKeyEvent
import androidx.compose.ui.input.key.type
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.unit.dp

private data class Shortcut(val keyCode: Int, val modifiers: Int) {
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
        fun from(event: KeyEvent): Shortcut? {
            val keyCode = event.keyCode
            if (KeyEvent.isModifierKey(keyCode) || keyCode == KeyEvent.KEYCODE_UNKNOWN) return null
            val modifiers = KeyEvent.normalizeMetaState(event.metaState) and MODIFIER_MASK
            if (modifiers == 0 && keyCode !in KeyEvent.KEYCODE_F1..KeyEvent.KEYCODE_F12) return null
            return Shortcut(keyCode, modifiers)
        }
    }
}

object WorkspaceHotkeys {
    private val defaultPalette = Shortcut(KeyEvent.KEYCODE_P, KeyEvent.META_CTRL_ON)
    private fun preferences(context: Context) = context.getSharedPreferences("workspace-hotkeys", Context.MODE_PRIVATE)

    private fun palette(context: Context): Shortcut? {
        val prefs = preferences(context)
        val keyCode = prefs.getInt("palette-key", KeyEvent.KEYCODE_UNKNOWN)
        return keyCode.takeUnless { it == KeyEvent.KEYCODE_UNKNOWN }?.let {
            Shortcut(it, prefs.getInt("palette-modifiers", 0))
        }
    }

    fun paletteLabel(context: Context): String = (palette(context) ?: defaultPalette).label

    fun matchesPalette(context: Context, event: KeyEvent): Boolean {
        val typed = Shortcut.from(event) ?: return false
        val configured = palette(context)
        return if (configured != null) typed == configured else typed == defaultPalette ||
            typed == Shortcut(KeyEvent.KEYCODE_P, KeyEvent.META_META_ON)
    }

    fun assignPalette(context: Context, event: KeyEvent): Boolean {
        val shortcut = Shortcut.from(event) ?: return false
        preferences(context).edit().putInt("palette-key", shortcut.keyCode)
            .putInt("palette-modifiers", shortcut.modifiers).apply()
        return true
    }

    fun resetPalette(context: Context) {
        preferences(context).edit().remove("palette-key").remove("palette-modifiers").apply()
    }
}

@Composable
fun WorkspaceHotkeySettings(onDismiss: () -> Unit) {
    val context = LocalContext.current
    var capturing by remember { mutableStateOf(false) }
    var label by remember { mutableStateOf(WorkspaceHotkeys.paletteLabel(context)) }
    val focus = remember { FocusRequester() }
    AlertDialog(
        onDismissRequest = onDismiss,
        title = { Text("Keyboard shortcuts") },
        text = {
            Column {
                ListItem(
                    headlineContent = { Text("Command Palette") },
                    trailingContent = { TextButton(onClick = { capturing = true }) { Text(label) } },
                )
                if (capturing) {
                    Box(
                        Modifier.fillMaxWidth().padding(12.dp).focusRequester(focus).onPreviewKeyEvent { event ->
                            if (event.type != KeyEventType.KeyDown) return@onPreviewKeyEvent false
                            if (WorkspaceHotkeys.assignPalette(context, event.nativeKeyEvent)) {
                                label = WorkspaceHotkeys.paletteLabel(context)
                                capturing = false
                                true
                            } else {
                                false
                            }
                        }.focusable().testTag("hotkey-capture"),
                    ) {
                        Text("Press a modifier and a key, or a function key.")
                    }
                    LaunchedEffect(Unit) { focus.requestFocus() }
                }
            }
        },
        confirmButton = { TextButton(onClick = onDismiss) { Text("Done") } },
        dismissButton = {
            TextButton(onClick = {
                WorkspaceHotkeys.resetPalette(context)
                label = WorkspaceHotkeys.paletteLabel(context)
                capturing = false
            }) { Text("Reset to default") }
        },
    )
}
