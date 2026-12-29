package io.f7z.spiti.plugin.mosaico

import androidx.compose.foundation.BorderStroke
import androidx.compose.foundation.clickable
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.lazy.LazyColumn
import androidx.compose.foundation.lazy.items
import androidx.compose.foundation.text.selection.SelectionContainer
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.automirrored.filled.Send
import androidx.compose.material3.Button
import androidx.compose.material3.ButtonDefaults
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.Checkbox
import androidx.compose.material3.CircularProgressIndicator
import androidx.compose.material3.DropdownMenu
import androidx.compose.material3.DropdownMenuItem
import androidx.compose.material3.HorizontalDivider
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.OutlinedTextField
import androidx.compose.material3.RadioButton
import androidx.compose.material3.Surface
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.runtime.Composable
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.collectAsState
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableStateMapOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.font.FontWeight
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import io.f7z.spiti.pluginkit.PluginActionResult
import io.f7z.spiti.pluginkit.PluginHostContext
import io.f7z.spiti.pluginkit.PluginTransportException
import io.f7z.spiti.pluginkit.SpitiPluginTheme
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.flow.StateFlow
import kotlinx.coroutines.launch

private data class MosaicoReplyTarget(val handle: String, val label: String)

private data class MosaicoConversation(
    val title: String,
    val subtitle: String,
    val messages: List<MosaicoMessage>,
    val targets: List<MosaicoReplyTarget>,
)

@Composable
internal fun MosaicoChannelView(
    logicalPath: String,
    context: PluginHostContext,
    localConfigRevision: StateFlow<Int>,
) {
    MosaicoConversationView(
        logicalPath = logicalPath,
        context = context,
        localConfigRevision = localConfigRevision,
        modifier = Modifier.testTag("mosaico-channel-view"),
    ) { bytes ->
        MosaicoWireJson.decodeChannel(bytes)?.let { channel ->
            MosaicoConversation(
                title = channel.channel.ifBlank { logicalPath },
                subtitle = channel.about,
                messages = channel.messages,
                targets = channel.onlineAgents.map { MosaicoReplyTarget(it.handle, "@${it.handle.trimStart('@')}") },
            )
        }
    }
}

@Composable
internal fun MosaicoSessionView(
    logicalPath: String,
    context: PluginHostContext,
    localConfigRevision: StateFlow<Int>,
) {
    MosaicoConversationView(
        logicalPath = logicalPath,
        context = context,
        localConfigRevision = localConfigRevision,
        modifier = Modifier.testTag("mosaico-session-view"),
    ) { bytes ->
        MosaicoWireJson.decodeSession(bytes)?.let { session ->
            val handle = session.handle.trimStart('@')
            MosaicoConversation(
                title = session.title.ifBlank { if (handle.isEmpty()) logicalPath else "@$handle" },
                subtitle = listOf(session.state, session.host, session.activity)
                    .filter(String::isNotBlank).joinToString(" · "),
                messages = session.messages,
                targets = if (handle.isEmpty()) emptyList() else listOf(MosaicoReplyTarget(session.handle, "@$handle")),
            )
        }
    }
}

@Composable
private fun MosaicoConversationView(
    logicalPath: String,
    context: PluginHostContext,
    localConfigRevision: StateFlow<Int>,
    modifier: Modifier,
    decode: (ByteArray) -> MosaicoConversation?,
) {
    val scope = rememberCoroutineScope()
    val configRevision by localConfigRevision.collectAsState()
    var conversation by remember(logicalPath) { mutableStateOf<MosaicoConversation?>(null) }
    var loadError by remember(logicalPath) { mutableStateOf<String?>(null) }
    var reload by remember(logicalPath) { mutableStateOf(0) }

    suspend fun performAction(action: suspend () -> PluginActionResult): String? =
        try {
            val result = action()
            if (result.ok) {
                result.updatedPayload?.let { artifact ->
                    decode(artifact.bytes)?.let { conversation = it }
                }
                null
            } else {
                result.message ?: "Mosaico couldn't complete the action."
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            error.message ?: "Couldn't connect to Mosaico."
        }

    LaunchedEffect(logicalPath, context, configRevision, reload) {
        loadError = null
        var receivedRevision = false
        try {
            context.subscribeVirtualStream(logicalPath).collect {
                receivedRevision = true
                val artifact = context.readVirtualResource(logicalPath)
                conversation = checkNotNull(decode(artifact.bytes)) { "Could not read the Mosaico conversation." }
                loadError = null
            }
            if (!receivedRevision && conversation == null && loadError == null) {
                loadError = "Mosaico stream closed before loading the conversation."
            }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: PluginTransportException.Unavailable) {
            loadError = error.detail
        } catch (error: PluginTransportException.ProviderFailure) {
            loadError = error.detail
        } catch (error: Exception) {
            loadError = error.message ?: "Couldn't load the Mosaico conversation."
        }
    }

    Column(modifier = modifier.fillMaxSize()) {
        val loaded = conversation
        val error = loadError
        when {
            error != null -> Column(
                modifier = Modifier.padding(16.dp),
                verticalArrangement = Arrangement.spacedBy(8.dp),
            ) {
                Text(error, color = MaterialTheme.colorScheme.error)
                TextButton(onClick = { reload++ }) { Text("Retry") }
            }
            loaded == null -> Box(modifier = Modifier.fillMaxSize(), contentAlignment = Alignment.Center) {
                CircularProgressIndicator()
            }
            else -> {
                LazyColumn(
                    modifier = Modifier.weight(1f).fillMaxWidth().padding(horizontal = 16.dp),
                    verticalArrangement = Arrangement.spacedBy(10.dp),
                ) {
                    item(key = "header") {
                        Column(modifier = Modifier.padding(top = 12.dp, bottom = 4.dp)) {
                            Text(loaded.title, style = MaterialTheme.typography.titleLarge)
                            if (loaded.subtitle.isNotBlank()) {
                                Text(loaded.subtitle, style = MaterialTheme.typography.bodySmall)
                            }
                        }
                    }
                    if (loaded.messages.isEmpty()) {
                        item(key = "empty") {
                            Text("No messages yet.", color = MaterialTheme.colorScheme.onSurfaceVariant)
                        }
                    }
                    items(loaded.messages, key = { it.id }) { message ->
                        MosaicoMessageCard(message) { eventId, answers ->
                            performAction { context.answerMosaicoQuestion(logicalPath, eventId, answers) }
                        }
                    }
                }
                HorizontalDivider()
                MosaicoReplyComposer(logicalPath, loaded.targets, scope) { target, message ->
                    performAction { context.sendMosaicoMessage(logicalPath, target, message) }
                }
            }
        }
    }
}

@Composable
private fun MosaicoReplyComposer(
    logicalPath: String,
    targets: List<MosaicoReplyTarget>,
    scope: CoroutineScope,
    send: suspend (String, String) -> String?,
) {
    var composer by remember(logicalPath) { mutableStateOf("") }
    var selectedHandle by remember(logicalPath) { mutableStateOf("") }
    var choosing by remember(logicalPath) { mutableStateOf(false) }
    var sending by remember(logicalPath) { mutableStateOf(false) }
    var sendError by remember(logicalPath) { mutableStateOf<String?>(null) }
    val target = targets.firstOrNull { it.handle == selectedHandle } ?: targets.firstOrNull()

    Column(modifier = Modifier.fillMaxWidth().padding(12.dp)) {
        if (target == null) {
            Text("No online agents to reply to.", style = MaterialTheme.typography.bodySmall)
        } else if (targets.size > 1) {
            Box {
                TextButton(onClick = { choosing = true }, enabled = !sending) { Text("To ${target.label}") }
                DropdownMenu(expanded = choosing, onDismissRequest = { choosing = false }) {
                    targets.forEach { choice ->
                        DropdownMenuItem(
                            text = { Text(choice.label) },
                            onClick = {
                                selectedHandle = choice.handle
                                choosing = false
                            },
                        )
                    }
                }
            }
        }
        sendError?.let { Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall) }
        Row(
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(8.dp),
        ) {
            OutlinedTextField(
                value = composer,
                onValueChange = { composer = it },
                placeholder = { Text("Message") },
                enabled = !sending,
                modifier = Modifier.weight(1f).testTag("mosaico-reply-input"),
                maxLines = 4,
            )
            IconButton(
                enabled = !sending && composer.isNotBlank() && target != null,
                modifier = Modifier.testTag("mosaico-reply-send"),
                onClick = {
                    val recipient = target ?: return@IconButton
                    val message = composer.trim()
                    sending = true
                    sendError = null
                    scope.launch {
                        try {
                            sendError = send(recipient.handle, message)
                            if (sendError == null) composer = ""
                        } finally {
                            sending = false
                        }
                    }
                },
            ) {
                Icon(Icons.AutoMirrored.Filled.Send, contentDescription = "Send message")
            }
        }
    }
}

@Composable
private fun MosaicoMessageCard(
    message: MosaicoMessage,
    onSubmitAnswers: suspend (String, List<MosaicoQuestionAnswer>) -> String?,
) {
    Card(
        modifier = Modifier.fillMaxWidth(),
        border = BorderStroke(1.dp, MaterialTheme.colorScheme.outlineVariant),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surface),
    ) {
        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(6.dp)) {
            Row(
                modifier = Modifier.fillMaxWidth(),
                horizontalArrangement = Arrangement.SpaceBetween,
                verticalAlignment = Alignment.CenterVertically,
            ) {
                Text(
                    text = if (message.isSelf) "You" else message.from.ifBlank { "Participant" },
                    style = MaterialTheme.typography.labelLarge,
                    fontWeight = FontWeight.SemiBold,
                )
                if (message.recipients.isNotEmpty()) {
                    Text(
                        text = "→ ${message.recipients.joinToString(", ")}",
                        style = MaterialTheme.typography.labelSmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 1,
                        overflow = TextOverflow.Ellipsis,
                    )
                }
            }
            if (message.body.isNotBlank()) {
                SelectionContainer {
                    Text(text = message.body, style = MaterialTheme.typography.bodyMedium)
                }
            }
            if (message.questions.isNotEmpty()) {
                MosaicoQuestionCard(
                    messageId = message.id,
                    questions = message.questions,
                    existingAnswer = message.answer,
                    onSubmitAnswers = onSubmitAnswers,
                )
            }
        }
    }
}

@Composable
private fun MosaicoQuestionCard(
    messageId: String,
    questions: List<MosaicoQuestion>,
    existingAnswer: MosaicoAnswerSummary?,
    onSubmitAnswers: suspend (String, List<MosaicoQuestionAnswer>) -> String?,
) {
    val selections = remember(messageId) { mutableStateMapOf<String, List<String>>() }
    val scope = rememberCoroutineScope()
    var submitting by remember(messageId) { mutableStateOf(false) }
    var submitted by remember(messageId) { mutableStateOf(false) }
    var submitError by remember(messageId) { mutableStateOf<String?>(null) }
    Surface(
        tonalElevation = 1.dp,
        shape = MaterialTheme.shapes.medium,
        modifier = Modifier.fillMaxWidth().padding(top = 4.dp),
    ) {
        Column(modifier = Modifier.padding(12.dp), verticalArrangement = Arrangement.spacedBy(10.dp)) {
            if (existingAnswer != null) {
                Text(
                    text = "Answered by ${existingAnswer.author}",
                    style = MaterialTheme.typography.labelMedium,
                    fontWeight = FontWeight.SemiBold,
                )
                for (a in existingAnswer.answers) {
                    Text(
                        text = "• ${a.questionId}: ${a.values.joinToString(", ")}",
                        style = MaterialTheme.typography.bodySmall,
                    )
                }
            } else if (submitted) {
                Text("Answers sent", style = MaterialTheme.typography.labelMedium)
            } else {
                for (q in questions) {
                    Text(q.title, style = MaterialTheme.typography.titleSmall, fontWeight = FontWeight.SemiBold)
                    q.description?.takeIf { it.isNotBlank() }?.let {
                        Text(it, style = MaterialTheme.typography.bodySmall, color = MaterialTheme.colorScheme.onSurfaceVariant)
                    }
                    when (q.kind) {
                        MosaicoQuestionKind.SINGLE_CHOICE -> {
                            val chosen = selections[q.id]?.firstOrNull()
                            for (opt in q.options) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable { selections[q.id] = listOf(opt.id) },
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    RadioButton(
                                        selected = chosen == opt.id,
                                        onClick = { selections[q.id] = listOf(opt.id) },
                                    )
                                    Text(opt.title, style = MaterialTheme.typography.bodyMedium)
                                }
                            }
                        }
                        MosaicoQuestionKind.MULTIPLE_CHOICE -> {
                            val chosen = selections[q.id].orEmpty().toSet()
                            for (opt in q.options) {
                                Row(
                                    modifier = Modifier
                                        .fillMaxWidth()
                                        .clickable {
                                            val next = if (opt.id in chosen) chosen - opt.id else chosen + opt.id
                                            selections[q.id] = next.toList()
                                        },
                                    verticalAlignment = Alignment.CenterVertically,
                                ) {
                                    Checkbox(
                                        checked = opt.id in chosen,
                                        onCheckedChange = {
                                            val next = if (opt.id in chosen) chosen - opt.id else chosen + opt.id
                                            selections[q.id] = next.toList()
                                        },
                                    )
                                    Text(opt.title, style = MaterialTheme.typography.bodyMedium)
                                }
                            }
                        }
                        MosaicoQuestionKind.FREEFORM -> {
                            val textVal = selections[q.id]?.firstOrNull().orEmpty()
                            OutlinedTextField(
                                value = textVal,
                                onValueChange = { selections[q.id] = listOf(it) },
                                placeholder = { Text("Your answer…") },
                                modifier = Modifier.fillMaxWidth(),
                            )
                        }
                    }
                }
                submitError?.let {
                    Text(it, color = MaterialTheme.colorScheme.error, style = MaterialTheme.typography.bodySmall)
                }
                val answers = questions.mapNotNull { question ->
                    selections[question.id].orEmpty().map(String::trim).filter(String::isNotEmpty)
                        .takeIf { it.isNotEmpty() }
                        ?.let { MosaicoQuestionAnswer(question.id, it) }
                }
                Button(
                    colors = ButtonDefaults.buttonColors(containerColor = SpitiPluginTheme.PrimaryActionLight),
                    enabled = !submitting && answers.isNotEmpty(),
                    onClick = {
                        submitting = true
                        submitError = null
                        scope.launch {
                            try {
                                submitError = onSubmitAnswers(messageId, answers)
                                submitted = submitError == null
                            } finally {
                                submitting = false
                            }
                        }
                    },
                ) {
                    Text("Submit Answers")
                }
            }
        }
    }
}
