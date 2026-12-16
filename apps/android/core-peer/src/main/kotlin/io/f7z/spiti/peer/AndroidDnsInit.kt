package io.f7z.spiti.peer

import android.content.Context

/**
 * Registers Android's JavaVM and Application Context with Iroh's n0-dns-resolver
 * (`ndk_context`) so system Wi-Fi/VPN DNS servers resolve via ConnectivityManager.
 */
object AndroidDnsInit {
    @Volatile
    private var initialized = false

    init {
        System.loadLibrary("notes_peer")
    }

    @JvmStatic
    private external fun nativeInitContext(applicationContext: Context)

    fun init(context: Context) {
        if (initialized) return
        synchronized(this) {
            if (!initialized) {
                nativeInitContext(context.applicationContext)
                initialized = true
            }
        }
    }
}
