package com.wonderlandcreation.pdfforge

import android.app.Activity
import android.content.Intent
import android.content.pm.PackageManager
import android.net.Uri
import android.nfc.NfcAdapter
import android.nfc.Tag
import android.nfc.tech.IsoDep
import android.os.Bundle
import android.os.Process
import android.provider.DocumentsContract
import android.provider.OpenableColumns
import android.provider.Settings
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodCall
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.io.IOException
import java.util.Collections
import java.util.concurrent.Executors

/**
 * Tutto ciò che PDFForge chiede direttamente ad Android:
 * - i PDF ricevuti da altre app ("Apri con", "Condividi")
 * - aprire un PDF e riscriverlo al suo posto (Storage Access Framework)
 * - la cartella privata delle bozze
 * - l'app predefinita per i PDF
 * - lo scambio di comandi con la carta d'identità via NFC
 *
 * Nessun permesso di archiviazione: i file arrivano sempre dall'utente.
 */
class MainActivity : FlutterActivity() {
    private var channel: MethodChannel? = null
    private var incoming: List<Uri> = emptyList()
    private var waiting: MethodChannel.Result? = null
    private var toCreate: ByteArray? = null
    private val worker = Executors.newSingleThreadExecutor()

    @Volatile
    private var card: IsoDep? = null

    override fun onCreate(savedInstanceState: Bundle?) {
        // Dopo una ricreazione l'intent è lo stesso: non riaprirlo.
        if (savedInstanceState == null) incoming = urisFrom(intent)
        super.onCreate(savedInstanceState)
        // Il PDF di prova di "Imposta come predefinita" serve solo ad aprire
        // la scelta di Android: qui sopra c'è già l'app aperta.
        if (isSample(intent) && !isTaskRoot) finish()
    }

    override fun onDestroy() {
        stopReader()
        held.values.removeAll { it === this }
        worker.shutdown()
        super.onDestroy()
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        channel = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "pdfforge/android").apply {
            setMethodCallHandler { call, result ->
                try {
                    handle(call, result)
                } catch (e: Exception) {
                    result.error("failed", e.message ?: e.toString(), null)
                }
            }
        }
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        val uris = urisFrom(intent)
        if (uris.isEmpty()) return
        incoming = uris
        channel?.invokeMethod("newFiles", null)
    }

    private fun handle(call: MethodCall, result: MethodChannel.Result) {
        when (call.method) {
            "take" -> {
                val uris = incoming
                incoming = emptyList()
                inBackground(result) { uris.map(::read) }
            }
            "openPdf" -> pick(
                result, OPEN,
                Intent(Intent.ACTION_OPEN_DOCUMENT)
                    .addCategory(Intent.CATEGORY_OPENABLE)
                    .setType("application/pdf")
                    .putExtra(Intent.EXTRA_MIME_TYPES, arrayOf("application/pdf", "application/x-pdf"))
            )
            "createPdf" -> {
                toCreate = call.argument("bytes")
                pick(
                    result, CREATE,
                    Intent(Intent.ACTION_CREATE_DOCUMENT)
                        .addCategory(Intent.CATEGORY_OPENABLE)
                        .setType("application/pdf")
                        .putExtra(Intent.EXTRA_TITLE, call.argument<String>("name"))
                )
            }
            "write" -> {
                val uri = Uri.parse(call.argument("uri")!!)
                val bytes: ByteArray = call.argument("bytes")!!
                inBackground(result) { write(uri, bytes); null }
            }
            "writable" -> result.success(writable(Uri.parse(call.arguments as String)))
            "keep" -> {
                val uri = Uri.parse(call.arguments as String)
                try {
                    contentResolver.takePersistableUriPermission(uri, READ_WRITE)
                } catch (_: SecurityException) {
                    // file ricevuto con un permesso valido solo per ora
                }
                result.success(null)
            }
            "release" -> {
                val uri = Uri.parse(call.arguments as String)
                try {
                    contentResolver.releasePersistableUriPermission(uri, READ_WRITE)
                } catch (_: SecurityException) {
                }
                result.success(null)
            }
            // noBackupFilesDir: le bozze non finiscono nel backup su Google
            "draftsDir" -> result.success(File(noBackupFilesDir, "bozze").apply { mkdirs() }.path)
            "hold" -> {
                held[call.arguments as String] = this
                result.success(null)
            }
            "unhold" -> {
                held.remove(call.arguments as String)
                result.success(null)
            }
            "held" -> result.success(held.keys.toList())
            "defaultApp" -> result.success(defaultPdfApp())
            "chooseDefault" -> result.success(chooseDefault(call.arguments as ByteArray))
            "hideDefaultHint" -> {
                prefs().edit().putBoolean("hideDefaultHint", true).apply()
                result.success(null)
            }
            "nfcState" -> {
                val nfc = NfcAdapter.getDefaultAdapter(this)
                result.success(if (nfc == null) "none" else if (nfc.isEnabled) "on" else "off")
            }
            "nfcSettings" -> {
                startActivity(Intent(Settings.ACTION_NFC_SETTINGS))
                result.success(null)
            }
            "nfcStart" -> {
                startReader()
                result.success(null)
            }
            "nfcStop" -> {
                stopReader()
                result.success(null)
            }
            "transceive" -> {
                val apdu = call.arguments as ByteArray
                worker.execute {
                    try {
                        val reply = (card ?: throw IOException("nessuna carta")).transceive(apdu)
                        runOnUiThread { result.success(reply) }
                    } catch (e: Exception) {
                        runOnUiThread { result.error("lost", e.message ?: e.toString(), null) }
                    }
                }
            }
            else -> result.notImplemented()
        }
    }

    private fun inBackground(result: MethodChannel.Result, work: () -> Any?) {
        Thread {
            try {
                val value = work()
                runOnUiThread { result.success(value) }
            } catch (e: Throwable) {
                runOnUiThread { result.error("failed", e.message ?: e.toString(), null) }
            }
        }.start()
    }

    private fun prefs() = getSharedPreferences("pdfforge", MODE_PRIVATE)

    // ------------------------------------------------------------- file

    private fun isSample(intent: Intent?) = intent?.data?.authority == "$packageName.sample"

    @Suppress("DEPRECATION")
    private fun urisFrom(intent: Intent?): List<Uri> = when (intent?.action) {
        Intent.ACTION_VIEW, Intent.ACTION_EDIT ->
            if (isSample(intent)) emptyList() else listOfNotNull(intent.data)
        Intent.ACTION_SEND -> listOfNotNull(intent.getParcelableExtra<Uri>(Intent.EXTRA_STREAM))
        Intent.ACTION_SEND_MULTIPLE ->
            intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM).orEmpty()
        else -> emptyList()
    }

    private fun pick(result: MethodChannel.Result, code: Int, intent: Intent) {
        waiting?.success(null)
        waiting = result
        @Suppress("DEPRECATION")
        startActivityForResult(
            intent.addFlags(READ_WRITE or Intent.FLAG_GRANT_PERSISTABLE_URI_PERMISSION), code
        )
    }

    @Deprecated("Deprecated in Java")
    override fun onActivityResult(requestCode: Int, resultCode: Int, data: Intent?) {
        if (requestCode != OPEN && requestCode != CREATE) {
            @Suppress("DEPRECATION")
            super.onActivityResult(requestCode, resultCode, data)
            return
        }
        val result = waiting ?: return
        waiting = null
        val bytes = toCreate
        toCreate = null
        val uri = data?.data
        if (resultCode != Activity.RESULT_OK || uri == null) {
            result.success(null)
        } else if (requestCode == OPEN) {
            inBackground(result) { read(uri) }
        } else {
            inBackground(result) {
                write(uri, bytes!!)
                mapOf("name" to displayName(uri), "uri" to uri.toString(), "writable" to true)
            }
        }
    }

    private fun read(uri: Uri): Map<String, Any?> {
        val bytes = contentResolver.openInputStream(uri)?.use { it.readBytes() }
            ?: throw IOException("file non leggibile")
        return mapOf(
            "name" to displayName(uri),
            "bytes" to bytes,
            "uri" to uri.toString(),
            "writable" to writable(uri)
        )
    }

    private fun write(uri: Uri, bytes: ByteArray) {
        val stream = try {
            contentResolver.openOutputStream(uri, "wt")
        } catch (_: Exception) {
            contentResolver.openOutputStream(uri, "rwt") // alcune app accettano solo questo
        } ?: throw IOException("file non scrivibile")
        stream.use { it.write(bytes) }
        // Controllo che il file sia intero: la bozza si cancella solo dopo.
        val size = contentResolver.openFileDescriptor(uri, "r")?.use { it.statSize } ?: -1
        if (size >= 0 && size != bytes.size.toLong()) throw IOException("scrittura incompleta")
    }

    private fun writable(uri: Uri): Boolean {
        if (uri.scheme != "content") return false
        val granted = checkUriPermission(
            uri, Process.myPid(), Process.myUid(), Intent.FLAG_GRANT_WRITE_URI_PERMISSION
        )
        if (granted != PackageManager.PERMISSION_GRANTED) return false
        if (!DocumentsContract.isDocumentUri(this, uri)) return true
        return try {
            contentResolver.query(uri, arrayOf(DocumentsContract.Document.COLUMN_FLAGS), null, null, null)
                ?.use { it.moveToFirst() && it.getInt(0) and DocumentsContract.Document.FLAG_SUPPORTS_WRITE != 0 }
                ?: false
        } catch (_: Exception) {
            false
        }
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

    // ------------------------------------------------- app predefinita

    private fun viewSample() = Intent(Intent.ACTION_VIEW)
        .setDataAndType(Uri.parse("content://$packageName.sample/${SampleProvider.NAME}"), "application/pdf")
        .addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)

    /** state: self = PDFForge, other = un'altra app, none = Android chiede ogni volta. */
    @Suppress("DEPRECATION")
    private fun defaultPdfApp(): Map<String, Any?> {
        val intent = viewSample()
        val apps = packageManager.queryIntentActivities(intent, PackageManager.MATCH_DEFAULT_ONLY)
        val best = packageManager.resolveActivity(intent, PackageManager.MATCH_DEFAULT_ONLY)?.activityInfo
        val state = when {
            best == null -> "none"
            best.packageName == packageName -> "self"
            apps.any { it.activityInfo.packageName == best.packageName && it.activityInfo.name == best.name } -> "other"
            else -> "none" // è la finestra di scelta di Android
        }
        return mapOf(
            "state" to state,
            "app" to if (state == "other") best?.loadLabel(packageManager)?.toString() else null,
            "package" to if (state == "other") best?.packageName else null,
            "hidden" to prefs().getBoolean("hideDefaultHint", false)
        )
    }

    /** Apre la scelta di Android, o le impostazioni dell'app che ora è predefinita. */
    private fun chooseDefault(sample: ByteArray): String {
        val other = defaultPdfApp()["package"] as String?
        if (other != null) {
            startActivity(
                Intent(Settings.ACTION_APPLICATION_DETAILS_SETTINGS, Uri.fromParts("package", other, null))
            )
            return "settings"
        }
        File(cacheDir, SampleProvider.NAME).writeBytes(sample)
        startActivity(viewSample())
        return "chooser"
    }

    // ------------------------------------------------------------- NFC

    private fun startReader() {
        val nfc = NfcAdapter.getDefaultAdapter(this) ?: throw IOException("NFC non disponibile")
        val options = Bundle().apply {
            // Il telefono non deve interrogare la carta mentre l'app calcola.
            putInt(NfcAdapter.EXTRA_READER_PRESENCE_CHECK_DELAY, 5000)
        }
        nfc.enableReaderMode(
            this, ::onCard,
            NfcAdapter.FLAG_READER_NFC_A or NfcAdapter.FLAG_READER_NFC_B or NfcAdapter.FLAG_READER_SKIP_NDEF_CHECK,
            options
        )
    }

    private fun onCard(tag: Tag) {
        val iso = IsoDep.get(tag)
        val event = try {
            if (iso == null) {
                "notCie"
            } else {
                iso.connect()
                iso.timeout = 10000 // la firma sul chip richiede tempo
                card = iso
                "ready"
            }
        } catch (_: Exception) {
            "lost"
        }
        runOnUiThread { channel?.invokeMethod("card", event) }
    }

    private fun stopReader() {
        try {
            card?.close()
        } catch (_: Exception) {
        }
        card = null
        try {
            NfcAdapter.getDefaultAdapter(this)?.disableReaderMode(this)
        } catch (_: Exception) {
        }
    }

    companion object {
        private const val OPEN = 7001
        private const val CREATE = 7002
        private const val READ_WRITE =
            Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_GRANT_WRITE_URI_PERMISSION

        /** Bozze aperte in questo momento, per non proporle in un'altra finestra. */
        private val held: MutableMap<String, MainActivity> = Collections.synchronizedMap(HashMap())
    }
}
