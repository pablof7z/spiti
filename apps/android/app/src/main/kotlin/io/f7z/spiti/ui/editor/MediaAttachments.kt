package io.f7z.spiti.ui.editor

import android.Manifest
import android.content.Context
import android.content.Intent
import android.content.pm.PackageManager
import android.graphics.Bitmap
import android.graphics.BitmapFactory
import android.graphics.ImageDecoder
import android.net.Uri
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
import androidx.compose.material.icons.filled.CameraAlt
import androidx.compose.material.icons.filled.Close
import androidx.compose.material.icons.filled.Image
import androidx.compose.material.icons.filled.PhotoLibrary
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
import androidx.compose.material3.Text
import androidx.compose.material3.TextButton
import androidx.compose.material3.TopAppBar
import androidx.compose.runtime.Composable
import androidx.compose.runtime.getValue
import androidx.compose.runtime.mutableFloatStateOf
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
import kotlinx.coroutines.launch
import kotlinx.coroutines.withContext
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
object WorkspaceMedia {
    const val MAX_DIMENSION = 1600
    const val MAX_BYTES = 900_000
    const val HARD_MAX_BYTES = 6 * 1024 * 1024

    private val DAY_FORMATTER: DateTimeFormatter = DateTimeFormatter.ofPattern("yyyyMMdd", Locale.US)

    fun makeAssetPath(
        date: LocalDate = LocalDate.now(),
        id: UUID = UUID.randomUUID(),
    ): String {
        val day = date.format(DAY_FORMATTER)
        val shortId = id.toString().replace("-", "").take(8).lowercase(Locale.ROOT)
        return "${WorkspacePath.ASSETS_DIRECTORY}/$day-$shortId.jpg"
    }

    fun markdownImageSyntax(
        assetPath: String,
        fromSourcePath: String,
        alt: String = "Photo",
    ): String {
        val relative = WorkspacePath.relativeAssetLink(assetPath = assetPath, fromSourcePath = fromSourcePath)
        val safeAlt = alt.replace("[", "").replace("]", "")
        return "![$safeAlt]($relative)"
    }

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
            val bytes = out.toByteArray()
            if (bytes.size <= HARD_MAX_BYTES) return bytes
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
    val hasCamera: Boolean,
) {
    var showSourceChooser by mutableStateOf(false)

    fun openPicker() {
        if (hasCamera) {
            showSourceChooser = true
        } else {
            onPickLibrary()
        }
    }

    fun chooseLibrary() {
        showSourceChooser = false
        onPickLibrary()
    }

    fun chooseCamera() {
        showSourceChooser = false
        onLaunchCamera()
    }
}

@OptIn(ExperimentalMaterial3Api::class)
@Composable
fun rememberPhotoAttachmentPicker(
    notePath: String,
    onPhotoReady: (assetPath: String, jpegBytes: ByteArray, markdownSnippet: String) -> Unit,
    onError: (String) -> Unit = {},
): PhotoAttachmentPickerState {
    val context = LocalContext.current
    val scope = rememberCoroutineScope()
    var pendingCameraUriString by rememberSaveable { mutableStateOf<String?>(null) }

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
            val assetPath = WorkspaceMedia.makeAssetPath()
            val snippet = WorkspaceMedia.markdownImageSyntax(assetPath = assetPath, fromSourcePath = notePath)
            onPhotoReady(assetPath, bytes, snippet)
        }
    }

    val pickVisualMediaLauncher = rememberLauncherForActivityResult(
        contract = ActivityResultContracts.PickVisualMedia(),
    ) { uri ->
        if (uri != null) {
            processCapturedUri(uri)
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
                    text = "Insert Photo",
                    style = MaterialTheme.typography.titleMedium,
                    modifier = Modifier.padding(horizontal = 20.dp, vertical = 8.dp),
                )
                ListItem(
                    headlineContent = { Text("Choose from Library") },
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
            }
        }
    }

    return state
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
) {
    val resolvedPath = remember(relativePath, sourcePath) {
        WorkspacePath.resolveAssetLink(relativePath, sourcePath)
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
