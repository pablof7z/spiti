package io.f7z.spiti

import androidx.test.platform.app.InstrumentationRegistry
import io.f7z.spiti.domain.views.ViewEvalOptions
import io.f7z.spiti.domain.views.ViewEvaluationResult
import io.f7z.spiti.domain.views.WorkspaceView
import io.f7z.spiti.peer.ViewEngineBridge
import org.junit.rules.ExternalResource
import uniffi.notes_peer.LocalNotes
import java.io.File
import kotlin.io.path.createTempDirectory

/** Evaluates Compose fixtures through the same engine as the workspace. */
class ViewEngineTestWorkspace : ExternalResource() {
    private lateinit var directory: File
    private lateinit var workspace: LocalNotes
    private var saved = emptyMap<String, String>()

    override fun before() {
        val cache = InstrumentationRegistry.getInstrumentation().targetContext.cacheDir.toPath()
        directory = createTempDirectory(cache, "spiti-view-ui").toFile()
        workspace = LocalNotes.open(directory.resolve("workspace.sqlite").absolutePath)
    }

    override fun after() {
        workspace.destroy()
        directory.deleteRecursively()
    }

    fun evaluate(
        markdownByPath: Map<String, String>,
        view: WorkspaceView,
        options: ViewEvalOptions = ViewEvalOptions(),
    ): ViewEvaluationResult {
        for ((path, markdown) in markdownByPath) {
            if (saved[path] != markdown) workspace.saveNote(path, markdown)
        }
        check(markdownByPath.keys.containsAll(saved.keys)) { "Fixture notes must remain present" }
        saved = markdownByPath.toMap()
        return ViewEngineBridge.evaluateView(workspace, view, options).also {
            check(it.executionError == null) { it.executionError.orEmpty() }
        }
    }
}
