package io.f7z.spiti

import android.content.Intent
import android.content.pm.PackageManager
import androidx.core.net.toUri
import androidx.test.ext.junit.runners.AndroidJUnit4
import androidx.test.platform.app.InstrumentationRegistry
import org.junit.Assert.assertFalse
import org.junit.Assert.assertTrue
import org.junit.Test
import org.junit.runner.RunWith

@RunWith(AndroidJUnit4::class)
class DeepLinkManifestTest {
    @Test
    fun claimsOnlyTheExactHttpsHandoffPaths() {
        val site = "https://notes.f7z.io"
        assertTrue(resolvesInSpiti("$site/invite#peer.synthetic"))
        assertTrue(resolvesInSpiti("$site/pair#pair.synthetic"))
        for (path in listOf("/invites", "/invite/extra", "/invite/", "/pairing", "/pair/extra", "/pair/")) {
            assertFalse("Spiti should leave $path in the browser", resolvesInSpiti(site + path))
        }
    }

    @Suppress("DEPRECATION") // The overload taking ResolveInfoFlags starts at API 33.
    private fun resolvesInSpiti(url: String): Boolean {
        val context = InstrumentationRegistry.getInstrumentation().targetContext
        val intent = Intent(Intent.ACTION_VIEW, url.toUri())
            .addCategory(Intent.CATEGORY_BROWSABLE)
            .setPackage(context.packageName)
        return context.packageManager.queryIntentActivities(intent, PackageManager.MATCH_DEFAULT_ONLY)
            .any { it.activityInfo.name == MainActivity::class.java.name }
    }
}
