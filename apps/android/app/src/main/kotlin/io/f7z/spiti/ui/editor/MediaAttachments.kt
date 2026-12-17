package io.f7z.spiti.ui.editor

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.media.MediaPlayer
import android.media.MediaRecorder
import android.net.Uri
import android.provider.OpenableColumns
import android.webkit.MimeTypeMap
import androidx.activity.compose.rememberLauncherForActivityResult
import androidx.activity.result.PickVisualMediaRequest
import androidx.activity.result.contract.ActivityResultContracts
import androidx.compose.foundation.Image
import androidx.compose.foundation.background
import androidx.compose.foundation.clickable
import androidx.compose.foundation.gestures.detectTapGestures
import androidx.compose.foundation.gestures.detectTransformGestures
import androidx.compose.foundation.layout.Arrangement
import androidx.compose.foundation.layout.Box
import androidx.compose.foundation.layout.Column
import androidx.compose.foundation.layout.Row
import androidx.compose.foundation.layout.Spacer
import androidx.compose.foundation.layout.fillMaxSize
import androidx.compose.foundation.layout.fillMaxWidth
import androidx.compose.foundation.layout.heightIn
import androidx.compose.foundation.layout.padding
import androidx.compose.foundation.layout.size
import androidx.compose.foundation.shape.RoundedCornerShape
import androidx.compose.material.icons.Icons
import androidx.compose.material.icons.filled.AttachFile
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Description
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.Mic
import androidx.compose.material.icons.filled.Pause
import androidx.compose.material.icons.filled.PhotoLibrary
import androidx.compose.material.icons.filled.PlayArrow
import androidx.compose.material.icons.filled.Share
import androidx.compose.material3.AlertDialog
import androidx.compose.material3.Card
import androidx.compose.material3.CardDefaults
import androidx.compose.material3.ExperimentalMaterial3Api
import androidx.compose.material3.Icon
import androidx.compose.material3.IconButton
import androidx.compose.material3.ListItem
import androidx.compose.material3.MaterialTheme
import androidx.compose.material3.ModalBottomSheet
import androidx.compose.material3.Scaffold
import androidx.compose.material3.Slider
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.CompositionLocalProvider
import androidx.compose.runtime.DisposableEffect
import androidx.compose.runtime.LaunchedEffect
import androidx.compose.runtime.staticCompositionLocalOf
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
import androidx.compose.runtime.mutableIntStateOf
import androidx.compose.runtime.mutableStateOf
import androidx.compose.runtime.produceState
import androidx.compose.runtime.remember
import androidx.compose.runtime.rememberCoroutineScope
import androidx.compose.runtime.saveable.rememberSaveable
import androidx.compose.runtime.setValue
import androidx.compose.ui.Alignment
import androidx.compose.ui.Modifier
import androidx.compose.ui.draw.clip
import androidx.compose.ui.geometry.Offset
import androidx.compose.ui.graphics.ImageBitmap
import androidx.compose.ui.graphics.asImageBitmap
import androidx.compose.ui.graphics.graphicsLayer
import androidx.compose.ui.input.pointer.pointerInput
import androidx.compose.ui.layout.ContentScale
import androidx.compose.ui.platform.LocalContext
import androidx.compose.ui.platform.testTag
import androidx.compose.ui.text.style.TextOverflow
import androidx.compose.ui.unit.dp
import androidx.compose.ui.window.Dialog
import androidx.compose.ui.window.DialogProperties
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.f7z.spiti.domain.workspace.WorkspacePath
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.delay
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
import uniffi.notes_peer.PeerAttachmentKind
import uniffi.notes_peer.classifyAttachmentKind
import uniffi.notes_peer.formatMarkdownDestination
import java.io.ByteArrayOutputStream
import java.io.File
import java.time.LocalDate
import java.time.format.DateTimeFormatter
import java.util.Locale
import java.util.UUID
import kotlin.math.max
import kotlin.math.roundToInt

/**
 * Cross-platform photo processing and attachment utilities matching iOS `WorkspaceMedia`:
 * - JPEG downscaled to max dimension 1600px, target max 900_000 bytes (hard protocol limit 6 MiB)
 * - Filenames formatted as `assets/yyyyMMdd-<8hex>.jpg`
 * - Markdown links generated directory-relative (`assets/...` at root, `../assets/...` nested)
 */
val LocalResolveEmbedAsset = staticCompositionLocalOf<(rawTarget: String, fromSourcePath: String) -> String?> {
    { rawTarget, _ -> WorkspacePath.normalizeAsset(rawTarget) }
}

object WorkspaceMedia {
    const val MAX_DIMENSION = 1600
    const val MAX_BYTES = 900_000

    fun isImagePath(path: String): Boolean =
        classifyAttachmentKind(path) == PeerAttachmentKind.IMAGE

    fun resolveIconAsset(
        rawIcon: String?,
        sourcePath: String,
        resolveEmbedAsset: (rawTarget: String, fromSourcePath: String) -> String?,
    ): String? {
        val trimmed = rawIcon?.trim()?.takeIf { it.isNotEmpty() } ?: return null
        if (!isImagePath(trimmed)) return null
        return resolveEmbedAsset(trimmed, sourcePath)
    }

    fun attachmentKind(path: String): PeerAttachmentKind =
        classifyAttachmentKind(path)

    fun markdownImageSyntax(
        assetPath: String,
        fromSourcePath: String,
        alt: String = "Photo",
    ): String {
        val relative = WorkspacePath.relativeAssetLink(assetPath = assetPath, fromSourcePath = fromSourcePath)
        val dest = formatMarkdownDestination(relative)
        val safeAlt = alt.replace("[", "").replace("]", "")
        return "![$safeAlt]($dest)"
    }

    fun queryDisplayName(context: Context, uri: Uri, fallback: String): String {
        context.contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { cursor ->
            if (cursor.moveToFirst()) {
                val idx = cursor.getColumnIndex(OpenableColumns.DISPLAY_NAME)
                if (idx >= 0) {
                    val name = cursor.getString(idx)?.trim()
                    if (!name.isNullOrEmpty()) return name
                }
            }
        }
        return uri.lastPathSegment?.substringAfterLast('/')?.takeIf { it.isNotBlank() } ?: fallback
    }

    fun copyUriToTempFile(context: Context, uri: Uri, originalFilename: String): File? = runCatching {
        val ext = originalFilename.substringAfterLast('.', "").takeIf { it.isNotEmpty() && it.length <= 12 }
        val suffix = if (ext != null) ".$ext" else ".bin"
        val out = File.createTempFile("spiti-import-", suffix, context.cacheDir)
        context.contentResolver.openInputStream(uri)?.use { input ->
            out.outputStream().use { output -> input.copyTo(output) }
        } ?: run {
            out.delete()
            return null
        }
        out
    }.getOrNull()

    fun openFileWithOsViewer(context: Context, file: File): Boolean = runCatching {
        val uri = FileProvider.getUriForFile(
            context,
            "${context.packageName}.fileprovider",
            file,
        )
        val ext = file.extension.lowercase(Locale.ROOT)
        val mime = MimeTypeMap.getSingleton().getMimeTypeFromExtension(ext) ?: "*/*"
        val intent = Intent(Intent.ACTION_VIEW).apply {
            setDataAndType(uri, mime)
            addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            addFlags(Intent.FLAG_ACTIVITY_NEW_TASK)
        }
        context.startActivity(intent)
        true
    }.getOrDefault(false)

    fun downscaleBitmap(
        bitmap: Bitmap,
        maxDimension: Int = MAX_DIMENSION,
    ): Bitmap {
        if (bitmap.width <= 0 || bitmap.height <= 0) return bitmap
        val longest = max(bitmap.width, bitmap.height)
        if (longest <= maxDimension) return bitmap
        val scale = maxDimension.toFloat() / longest.toFloat()
        val targetW = max(1, (bitmap.width * scale).roundToInt())
        val targetH = max(1, (bitmap.height * scale).roundToInt())
        return Bitmap.createScaledBitmap(bitmap, targetW, targetH, true)
    }

    fun preparePhotoJpeg(
        bitmap: Bitmap,
        maxDimension: Int = MAX_DIMENSION,
        maxBytes: Int = MAX_BYTES,
    ): ByteArray? {
        if (bitmap.width <= 0 || bitmap.height <= 0) return null
        val resized = downscaleBitmap(bitmap, maxDimension = maxDimension)
        val qualities = intArrayOf(82, 72, 60, 48, 36)
        for (q in qualities) {
            val out = ByteArrayOutputStream()
            if (resized.compress(Bitmap.CompressFormat.JPEG, q, out)) {
                val bytes = out.toByteArray()
                if (bytes.size <= maxBytes) return bytes
            }
        }
        val smallerMax = max(640, (maxDimension * 0.6f).roundToInt())
        val smaller = downscaleBitmap(resized, maxDimension = smallerMax)
        val out = ByteArrayOutputStream()
        if (smaller.compress(Bitmap.CompressFormat.JPEG, 45, out)) {
            return out.toByteArray()
        }
        return null
    }

    fun processPhotoFromUri(context: Context, uri: Uri): ByteArray? {
        return runCatching {
            val source = ImageDecoder.createSource(context.contentResolver, uri)
            val decoded = ImageDecoder.decodeBitmap(source) { decoder, _, _ ->
                decoder.allocator = ImageDecoder.ALLOCATOR_SOFTWARE
            }
            preparePhotoJpeg(decoded)
        }.getOrNull()
    }
}

data class PhotoLightboxPayload(
    val assetPath: String,
    val alt: String,
)

class PhotoAttachmentPickerState(
    private val onPickLibrary: () -> Unit,
    private val onLaunchCamera: () -> Unit,
    private val onRecordVoiceNote: () -> Unit,
    private val onChooseFile: () -> Unit,
    val hasCamera: Boolean,
) {
    var showSourceChooser by mutableStateOf(false)

    fun openPicker() {
        showSourceChooser = true
    }

    fun chooseLibrary() {
        showSourceChooser = false
        onPickLibrary()
    }

    fun chooseCamera() {
        showSourceChooser = false
        onLaunchCamera()
    }

    fun chooseVoiceNote() {
        showSourceChooser = false
        onRecordVoiceNote()
    }

    fun chooseFile() {
        showSourceChooser = false
        onChooseFile()
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun rememberPhotoAttachmentPicker(
    notePath: String,
    onFileReady: (file: File, originalFilename: String) -> Unit,
    onError: (String) -> Unit = {},
): PhotoAttachmentPickerState {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var pendingCameraUriString by rememberSaveable { mutableStateOf<String?>(null) }
    var showingVoiceRecorder by remember { mutableStateOf(false) }

    val hasCamera = remember(context) {
        context.packageManager.hasSystemFeature(PackageManager.FEATURE_CAMERA_ANY)
    }

    fun processCapturedUri(uri: Uri) {
        scope.launch {
            val bytes = withContext(Dispatchers.IO) {
                WorkspaceMedia.processPhotoFromUri(context, uri)
            }
            if (bytes == null || bytes.isEmpty()) {
                onError("Couldn't process that photo. Try another image.")
                return@launch
            }
            val tempFile = withContext(Dispatchers.IO) {
                File.createTempFile("spiti-photo-", ".jpg", context.cacheDir).apply { writeBytes(bytes) }
            }
            val filename = WorkspaceMedia.queryDisplayName(context, uri, "photo.jpg")
            onFileReady(tempFile, filename)
        }
    }

    val pickVisualMediaLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.PickVisualMedia(),
    ) { uri ->
        if (uri != null) {
            processCapturedUri(uri)
        }
    }

    val openDocumentLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.OpenDocument(),
    ) { uri ->
        if (uri != null) {
            scope.launch {
                val filename = WorkspaceMedia.queryDisplayName(context, uri, "attachment.bin")
                if (filename.lowercase(Locale.ROOT).endsWith(".md")) {
                    onError("Markdown files cannot be attached to a note.")
                    return@launch
                }
                val tempFile = withContext(Dispatchers.IO) {
                    WorkspaceMedia.copyUriToTempFile(context, uri, filename)
                }
                if (tempFile == null) {
                    onError("Couldn't read that file.")
                    return@launch
                }
                onFileReady(tempFile, filename)
            }
        }
    }

    val takePictureLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.TakePicture(),
    ) { success ->
        val uriString = pendingCameraUriString
        pendingCameraUriString = null
        if (success && uriString != null) {
            processCapturedUri(Uri.parse(uriString))
        }
    }

    fun startCameraCapture() {
        runCatching {
            val cameraDir = File(context.cacheDir, "camera").apply { mkdirs() }
            val photoFile = File(cameraDir, "capture-${System.currentTimeMillis()}.jpg")
            val uri = FileProvider.getUriForFile(
                context,
                "${context.packageName}.fileprovider",
                photoFile,
            )
            pendingCameraUriString = uri.toString()
            takePictureLauncher.launch(uri)
        }.onFailure {
            onError("Couldn't open the camera.")
        }
    }

    val cameraPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission(),
    ) { granted ->
        if (granted) {
            startCameraCapture()
        } else {
            onError("Camera permission is required to take a photo.")
        }
    }

    val audioPermissionLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.RequestPermission(),
    ) { granted ->
        if (granted) {
            showingVoiceRecorder = true
        } else {
            onError("Microphone permission is required to record a voice note.")
        }
    }

    val state = remember(notePath, hasCamera) {
        PhotoAttachmentPickerState(
            onPickLibrary = {
                pickVisualMediaLauncher.launch(
                    PickVisualMediaRequest(ActivityResultContracts.PickVisualMedia.ImageOnly)
                )
            },
            onLaunchCamera = {
                val granted = ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.CAMERA,
                ) == PackageManager.PERMISSION_GRANTED
                if (granted) {
                    startCameraCapture()
                } else {
                    cameraPermissionLauncher.launch(Manifest.permission.CAMERA)
                }
            },
            onRecordVoiceNote = {
                val granted = ContextCompat.checkSelfPermission(
                    context,
                    Manifest.permission.RECORD_AUDIO,
                ) == PackageManager.PERMISSION_GRANTED
                if (granted) {
                    showingVoiceRecorder = true
                } else {
                    audioPermissionLauncher.launch(Manifest.permission.RECORD_AUDIO)
                }
            },
            onChooseFile = {
                openDocumentLauncher.launch(arrayOf("*/*"))
            },
            hasCamera = hasCamera,
        )
    }

    if (state.showSourceChooser) {
        ModalBottomSheet(
            onDismissRequest = { state.showSourceChooser = false },
        ) {
            Column(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(bottom = 24.dp),
            ) {
                Text(
                    text = "Attach",
                    style = MaterialTheme.typography.titleMedium,
                    modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp),
                )
                ListItem(
                    headlineContent = { Text("Photo Library") },
                    leadingContent = { Icon(Icons.Default.PhotoLibrary, contentDescription = null) },
                    modifier = Modifier
                        .clickable { state.chooseLibrary() }
                        .testTag("photo-source-library"),
                )
                if (state.hasCamera) {
                    ListItem(
                        headlineContent = { Text("Take Photo") },
                        leadingContent = { Icon(Icons.Default.CameraAlt, contentDescription = null) },
                        modifier = Modifier
                            .clickable { state.chooseCamera() }
                            .testTag("photo-source-camera"),
                    )
                }
                ListItem(
                    headlineContent = { Text("Record Voice Note") },
                    leadingContent = { Icon(Icons.Default.Mic, contentDescription = null) },
                    modifier = Modifier
                        .clickable { state.chooseVoiceNote() }
                        .testTag("attach-source-voice"),
                )
                ListItem(
                    headlineContent = { Text("Choose File") },
                    leadingContent = { Icon(Icons.Default.AttachFile, contentDescription = null) },
                    modifier = Modifier
                        .clickable { state.chooseFile() }
                        .testTag("attach-source-file"),
                )
            }
        }
    }

    if (showingVoiceRecorder) {
        VoiceNoteRecorderDialog(
            onFinish = { file ->
                showingVoiceRecorder = false
                onFileReady(file, file.name)
            },
            onDismiss = {
                showingVoiceRecorder = false
            },
            onError = { msg ->
                showingVoiceRecorder = false
                onError(msg)
            },
        )
    }

    return state
}

@Composable
private fun VoiceNoteRecorderDialog(
    onFinish: (File) -> Unit,
    onDismiss: () -> Unit,
    onError: (String) -> Unit,
) {
    val context = LocalContext.current
    var elapsedSeconds by remember { mutableIntStateOf(0) }
    var recorder by remember { mutableStateOf<MediaRecorder?>(null) }
    var outputFile by remember { mutableStateOf<File?>(null) }

    DisposableEffect(Unit) {
        val formatter = DateTimeFormatter.ofPattern("yyyy-MM-dd-HHmmss", Locale.US)
        val stamp = java.time.LocalDateTime.now().format(formatter)
        val target = File(context.cacheDir, "voice-note-$stamp.m4a")
        val rec = runCatching {
            MediaRecorder(context).apply {
                setAudioSource(MediaRecorder.AudioSource.MIC)
                setOutputFormat(MediaRecorder.OutputFormat.MPEG_4)
                setAudioEncoder(MediaRecorder.AudioEncoder.AAC)
                setAudioEncodingBitRate(64_000)
                setAudioSamplingRate(44_100)
                setOutputFile(target.absolutePath)
                prepare()
                start()
            }
        }.getOrNull()
        if (rec == null) {
            target.delete()
            onError("Couldn't start voice recording.")
        } else {
            outputFile = target
            recorder = rec
        }
        onDispose {
            runCatching { recorder?.stop() }
            runCatching { recorder?.release() }
            recorder = null
        }
    }

    LaunchedEffect(recorder) {
        while (recorder != null) {
            delay(1000)
            elapsedSeconds += 1
        }
    }

    val mins = elapsedSeconds / 60
    val secs = elapsedSeconds % 60
    AlertDialog(
        onDismissRequest = {
            runCatching { recorder?.stop() }
            runCatching { recorder?.release() }
            recorder = null
            outputFile?.delete()
            onDismiss()
        },
        title = { Text("Voice Note") },
        text = { Text(String.format(Locale.US, "Recording %d:%02d", mins, secs)) },
        confirmButton = {
            TextButton(onClick = {
                val rec = recorder
                recorder = null
                runCatching { rec?.stop() }
                runCatching { rec?.release() }
                val file = outputFile
                outputFile = null
                if (file != null && file.exists() && file.length() > 0L) {
                    onFinish(file)
                } else {
                    file?.delete()
                    onDismiss()
                }
            }) {
                Text("Stop & Attach")
            }
        },
        dismissButton = {
            TextButton(onClick = {
                val rec = recorder
                recorder = null
                runCatching { rec?.stop() }
                runCatching { rec?.release() }
                outputFile?.delete()
                outputFile = null
                onDismiss()
            }) {
                Text("Cancel")
            }
        },
    )
}

@Composable
fun InlinePhotoCard(
    relativePath: String,
    altText: String,
    sourcePath: String,
    assetRevision: Int,
    readAssetBytes: (String) -> ByteArray?,
    onOpenLightbox: (assetPath: String, alt: String) -> Unit,
    modifier: Modifier = Modifier,
    localAssetFile: ((String) -> File?)? = null,
) {
    val resolveEmbedAsset = LocalResolveEmbedAsset.current
    val resolvedPath = remember(relativePath, sourcePath, resolveEmbedAsset) {
        resolveEmbedAsset(relativePath, sourcePath)
    }
    val kind = remember(resolvedPath, relativePath) {
        WorkspaceMedia.attachmentKind(resolvedPath ?: relativePath)
    }
    val localFile = remember(resolvedPath, assetRevision, localAssetFile) {
        resolvedPath?.let { localAssetFile?.invoke(it) }
    }
    val filename = remember(resolvedPath, relativePath, altText) {
        (resolvedPath ?: relativePath).substringAfterLast('/').ifBlank { altText.ifBlank { "Attachment" } }
    }

    if (kind == PeerAttachmentKind.AUDIO && localFile != null) {
        InlineAudioAttachmentCard(file = localFile, filename = filename, modifier = modifier)
        return
    }
    if (kind == PeerAttachmentKind.FILE && localFile != null) {
        FileAttachmentChipCard(file = localFile, filename = filename, modifier = modifier)
        return
    }

    val rawBytes = remember(resolvedPath, assetRevision) {
        resolvedPath?.let { readAssetBytes(it) }
    }
    val bitmap by produceState<ImageBitmap?>(initialValue = null, key1 = resolvedPath, key2 = rawBytes) {
        value = if (rawBytes != null) {
            withContext(Dispatchers.Default) {
                runCatching {
                    BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size)?.asImageBitmap()
                }.getOrNull()
            }
        } else {
            null
        }
    }

    Card(
        shape = RoundedCornerShape(12.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        modifier = modifier
            .fillMaxWidth()
            .then(
                if (resolvedPath != null) {
                    Modifier.clickable { onOpenLightbox(resolvedPath, altText) }
                } else {
                    Modifier
                }
            )
            .testTag("inline-photo-card"),
    ) {
        val decodedBitmap = bitmap
        if (decodedBitmap != null) {
            Column(modifier = Modifier.fillMaxWidth()) {
                // Uncropped inline photo preserving aspect ratio
                Image(
                    bitmap = decodedBitmap,
                    contentDescription = altText.ifBlank { "Photo" },
                    contentScale = ContentScale.Fit,
                    modifier = Modifier
                        .fillMaxWidth()
                        .heightIn(max = 380.dp)
                        .clip(RoundedCornerShape(12.dp)),
                )
                if (altText.isNotBlank() && !altText.equals("Photo", ignoreCase = true)) {
                    Text(
                        text = altText,
                        style = MaterialTheme.typography.bodySmall,
                        color = MaterialTheme.colorScheme.onSurfaceVariant,
                        maxLines = 2,
                        overflow = TextOverflow.Ellipsis,
                        modifier = Modifier.padding(horizontal = 12.dp, vertical = 8.dp),
                    )
                }
            }
        } else {
            Row(
                modifier = Modifier
                    .fillMaxWidth()
                    .padding(14.dp),
                verticalAlignment = Alignment.CenterVertically,
                horizontalArrangement = Arrangement.spacedBy(10.dp),
            ) {
                Icon(
                    imageVector = Icons.Default.Image,
                    contentDescription = null,
                    tint = MaterialTheme.colorScheme.onSurfaceVariant,
                )
                Text(
                    text = altText.ifBlank { "Attachment pending sync ($relativePath)" },
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                    maxLines = 2,
                    overflow = TextOverflow.Ellipsis,
                )
            }
        }
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun FullScreenPhotoViewerDialog(
    payload: PhotoLightboxPayload,
    assetRevision: Int,
    readAssetBytes: (String) -> ByteArray?,
    onDismiss: () -> Unit,
) {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    val rawBytes = remember(payload.assetPath, assetRevision) {
        readAssetBytes(payload.assetPath)
    }
    val bitmap by produceState<ImageBitmap?>(initialValue = null, key1 = payload.assetPath, key2 = rawBytes) {
        value = if (rawBytes != null) {
            withContext(Dispatchers.Default) {
                runCatching {
                    BitmapFactory.decodeByteArray(rawBytes, 0, rawBytes.size)?.asImageBitmap()
                }.getOrNull()
            }
        } else {
            null
        }
    }
    var scale by remember(payload.assetPath) { mutableFloatStateOf(1f) }
    var offset by remember(payload.assetPath) { mutableStateOf(Offset.Zero) }
    var shareError by remember { mutableStateOf<String?>(null) }

    Dialog(
        onDismissRequest = onDismiss,
        properties = DialogProperties(usePlatformDefaultWidth = false),
    ) {
        Scaffold(
            modifier = Modifier
                .fillMaxSize()
                .testTag("photo-lightbox-dialog"),
            topBar = {
                TopAppBar(
                    title = {
                        Text(
                            text = payload.alt.ifBlank { "Photo" },
                            maxLines = 1,
                            overflow = TextOverflow.Ellipsis,
                        )
                    },
                    navigationIcon = {
                        IconButton(
                            onClick = onDismiss,
                            modifier = Modifier.testTag("photo-lightbox-close"),
                        ) {
                            Icon(Icons.Default.Close, contentDescription = "Close photo")
                        }
                    },
                    actions = {
                        if (rawBytes != null) {
                            IconButton(
                                onClick = {
                                    scope.launch {
                                        val shared = withContext(Dispatchers.IO) {
                                            runCatching {
                                                val exportDir = File(context.cacheDir, "exports").apply { mkdirs() }
                                                val fileName = payload.assetPath.substringAfterLast('/')
                                                    .ifBlank { "spiti-photo.jpg" }
                                                val targetFile = File(exportDir, fileName)
                                                targetFile.writeBytes(rawBytes)
                                                FileProvider.getUriForFile(
                                                    context,
                                                    "${context.packageName}.fileprovider",
                                                    targetFile,
                                                )
                                            }.getOrNull()
                                        }
                                        if (shared == null) {
                                            shareError = "Couldn't prepare photo for sharing."
                                        } else {
                                            val intent = Intent(Intent.ACTION_SEND).apply {
                                                type = "image/jpeg"
                                                putExtra(Intent.EXTRA_STREAM, shared)
                                                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
                                            }
                                            context.startActivity(Intent.createChooser(intent, "Share Photo"))
                                        }
                                    }
                                },
                                modifier = Modifier.testTag("photo-lightbox-share"),
                            ) {
                                Icon(Icons.Default.Share, contentDescription = "Share photo")
                            }
                        }
                    },
                )
            },
        ) { innerPadding ->
            Box(
                modifier = Modifier
                    .fillMaxSize()
                    .padding(innerPadding)
                    .background(MaterialTheme.colorScheme.background),
                contentAlignment = Alignment.Center,
            ) {
                val decodedBitmap = bitmap
                if (decodedBitmap != null) {
                    Image(
                        bitmap = decodedBitmap,
                        contentDescription = payload.alt.ifBlank { "Photo" },
                        contentScale = ContentScale.Fit,
                        modifier = Modifier
                            .fillMaxSize()
                            .pointerInput(payload.assetPath) {
                                detectTransformGestures { _, pan, zoom, _ ->
                                    val nextScale = (scale * zoom).coerceIn(1f, 4f)
                                    scale = nextScale
                                    offset = if (nextScale > 1.05f) {
                                        offset + pan
                                    } else {
                                        Offset.Zero
                                    }
                                }
                            }
                            .pointerInput(payload.assetPath) {
                                detectTapGestures(
                                    onDoubleTap = {
                                        if (scale > 1.2f) {
                                            scale = 1f
                                            offset = Offset.Zero
                                        } else {
                                            scale = 2.4f
                                        }
                                    },
                                )
                            }
                            .graphicsLayer(
                                scaleX = scale,
                                scaleY = scale,
                                translationX = offset.x,
                                translationY = offset.y,
                            ),
                    )
                } else {
                    Column(
                        modifier = Modifier.padding(24.dp),
                        horizontalAlignment = Alignment.CenterHorizontally,
                        verticalArrangement = Arrangement.spacedBy(8.dp),
                    ) {
                        Icon(
                            imageVector = Icons.Default.Image,
                            contentDescription = null,
                            modifier = Modifier.size(48.dp),
                            tint = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                        Text(
                            text = "Photo unavailable",
                            style = MaterialTheme.typography.titleMedium,
                        )
                        Text(
                            text = "This photo may still be syncing from another household device.",
                            style = MaterialTheme.typography.bodyMedium,
                            color = MaterialTheme.colorScheme.onSurfaceVariant,
                        )
                    }
                }
            }
        }
    }

    if (shareError != null) {
        AlertDialog(
            onDismissRequest = { shareError = null },
            title = { Text("Share Photo") },
            text = { Text(shareError!!) },
            confirmButton = {
                TextButton(onClick = { shareError = null }) {
                    Text("OK")
                }
            },
        )
    }
}

@Composable
fun InlineAudioAttachmentCard(
    file: File,
    filename: String,
    modifier: Modifier = Modifier,
) {
    var isPlaying by remember(file.absolutePath) { mutableStateOf(false) }
    var positionMs by remember(file.absolutePath) { mutableIntStateOf(0) }
    var durationMs by remember(file.absolutePath) { mutableIntStateOf(1) }
    var player by remember(file.absolutePath) { mutableStateOf<MediaPlayer?>(null) }

    DisposableEffect(file.absolutePath) {
        onDispose {
            runCatching { player?.stop() }
            runCatching { player?.release() }
            player = null
            isPlaying = false
        }
    }

    LaunchedEffect(isPlaying, player) {
        while (isPlaying && player != null) {
            positionMs = runCatching { player?.currentPosition ?: 0 }.getOrDefault(0)
            delay(250)
        }
    }

    Card(
        shape = RoundedCornerShape(12.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        modifier = modifier
            .fillMaxWidth()
            .testTag("inline-audio-card"),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 12.dp, vertical = 10.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(10.dp),
        ) {
            IconButton(
                onClick = {
                    val existing = player
                    if (existing != null) {
                        if (existing.isPlaying) {
                            existing.pause()
                            isPlaying = false
                        } else {
                            existing.start()
                            isPlaying = true
                        }
                    } else {
                        val created = runCatching {
                            MediaPlayer().apply {
                                setDataSource(file.absolutePath)
                                prepare()
                                setOnCompletionListener {
                                    isPlaying = false
                                    positionMs = 0
                                }
                            }
                        }.getOrNull()
                        if (created != null) {
                            durationMs = max(1, created.duration)
                            player = created
                            created.start()
                            isPlaying = true
                        }
                    }
                },
            ) {
                Icon(
                    imageVector = if (isPlaying) Icons.Default.Pause else Icons.Default.PlayArrow,
                    contentDescription = if (isPlaying) "Pause $filename" else "Play $filename",
                )
            }
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = filename,
                    style = MaterialTheme.typography.bodyMedium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Slider(
                    value = positionMs.toFloat().coerceIn(0f, durationMs.toFloat()),
                    onValueChange = { next ->
                        positionMs = next.toInt()
                        runCatching { player?.seekTo(positionMs) }
                    },
                    valueRange = 0f..durationMs.toFloat(),
                    enabled = player != null,
                )
            }
        }
    }
}

@Composable
fun FileAttachmentChipCard(
    file: File,
    filename: String,
    modifier: Modifier = Modifier,
) {
    val context = LocalContext.current
    var openError by remember { mutableStateOf<String?>(null) }
    val sizeLabel = remember(file.absolutePath) {
        android.text.format.Formatter.formatShortFileSize(context, file.length())
    }

    Card(
        shape = RoundedCornerShape(12.dp),
        colors = CardDefaults.cardColors(containerColor = MaterialTheme.colorScheme.surfaceContainerLow),
        modifier = modifier
            .fillMaxWidth()
            .clickable {
                if (!WorkspaceMedia.openFileWithOsViewer(context, file)) {
                    openError = "No app installed to open $filename."
                }
            }
            .testTag("inline-file-chip"),
    ) {
        Row(
            modifier = Modifier
                .fillMaxWidth()
                .padding(horizontal = 14.dp, vertical = 12.dp),
            verticalAlignment = Alignment.CenterVertically,
            horizontalArrangement = Arrangement.spacedBy(12.dp),
        ) {
            Icon(
                imageVector = Icons.Default.Description,
                contentDescription = null,
                tint = MaterialTheme.colorScheme.onSurfaceVariant,
            )
            Column(modifier = Modifier.weight(1f)) {
                Text(
                    text = filename,
                    style = MaterialTheme.typography.bodyMedium,
                    maxLines = 1,
                    overflow = TextOverflow.Ellipsis,
                )
                Text(
                    text = sizeLabel,
                    style = MaterialTheme.typography.bodySmall,
                    color = MaterialTheme.colorScheme.onSurfaceVariant,
                )
            }
        }
    }

    if (openError != null) {
        AlertDialog(
            onDismissRequest = { openError = null },
            title = { Text("Open Attachment") },
            text = { Text(openError!!) },
            confirmButton = {
                TextButton(onClick = { openError = null }) {
                    Text("OK")
                }
            },
        )
    }
}
