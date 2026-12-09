package com.wonderlandcreation.pdfforge

import android.content.Intent
import android.net.Uri
import android.os.Build
import android.os.Bundle
import android.provider.OpenableColumns
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel

/**
 * Riceve i PDF aperti da altre app ("Apri con" / "Condividi").
 * Il file viene letto qui (content:// URI con permesso temporaneo concesso
 * dall'app mittente) e passato a Flutter come {name, bytes}.
 * Nessun permesso di archiviazione necessario.
 */
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var pending: Uri? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Dopo una rotazione/ricreazione l'intent è lo stesso: non riaprirlo.
        if (savedInstanceState == null) pending = uriFrom(intent)
        super.onCreate(savedInstanceState)
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL).apply {
            setMethodCallHandler { call, result ->
                if (call.method != "take") {
                    result.notImplemented()
                    return@setMethodCallHandler
                }
                val uri = pending
                pending = null
                if (uri == null) result.success(null) else read(uri, result)
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val uri = uriFrom(intent) ?: return
        pending = uri
        channel?.invokeMethod("newFile", null)
    }

    private fun uriFrom(intent: Intent?): Uri? = when (intent?.action) {
        Intent.ACTION_VIEW -> intent.data
        Intent.ACTION_SEND ->
            if (Build.VERSION.SDK_INT >= 33) intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
            else @Suppress("DEPRECATION") intent.getParcelableExtra(Intent.EXTRA_STREAM)
        else -> null
    }

    private fun read(uri: Uri, result: MethodChannel.Result) {
        Thread {
            try {
                val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
                    ?: throw IllegalStateException("file non leggibile")
                val name = displayName(uri)
                runOnUiThread { result.success(mapOf("name" to name, "bytes" to bytes)) }
            } catch (e: Throwable) {
                runOnUiThread { result.error("read_failed", e.message ?: e.toString(), null) }
            }
        }.start()
    }

    private fun displayName(uri: Uri): String {
        var name: String? = null
        try {
            contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use { c ->
                if (c.moveToFirst() && !c.isNull(0)) name = c.getString(0)
            }
        } catch (_: Exception) {
        }
        val n = name ?: uri.lastPathSegment?.substringAfterLast('/') ?: "Documento"
        return if (n.lowercase().endsWith(".pdf")) n else "$n.pdf"
    }

    companion object {
        private const val CHANNEL = "pdfforge/incoming"
    }
}
