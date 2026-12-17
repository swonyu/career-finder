package org.example.careerfinder

import android.app.ActivityManager
import android.content.ContentProvider
import android.content.ContentProviderClient
import android.content.ContentValues
import android.content.Context
import android.content.ContextWrapper
import android.database.Cursor
import android.net.Uri
import android.os.Binder
import android.os.Build
import android.os.Bundle
import android.os.CancellationSignal
import android.os.DeadObjectException
import android.os.ParcelFileDescriptor
import android.os.Process
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.suspendCancellableCoroutine
import org.json.JSONObject
import java.io.File
import java.io.FileNotFoundException
import java.io.IOException

// Only Android 8's framework reads the previous PDFium error before opening the next file.
internal object OreoPDF {
    val required: Boolean get() = Build.VERSION.SDK_INT in 26..27

    // On Oreo the native stream is empty. Both text streams contain at most
    // 12 * 4000 UTF-16 units plus page separators; each unit can cost 6 JSON bytes.
    const val MAX_RESULT_BYTES = 640 * 1024

    suspend fun read(context: Context, file: File): CVDocumentText = suspendCancellableCoroutine { result ->
        val signal = CancellationSignal()
        result.invokeOnCancellation { signal.cancel() }
        result.resumeWith(runCatching { request(context, file, "read", signal) })
    }

    fun validate(context: Context, file: File) {
        request(context, file, "validate", CancellationSignal())
    }

    // ponytail: one serialized worker per document on API 26-27; remove when minSdk reaches 28.
    // Only request() accesses this under its monitor. If retirement itself fails,
    // the next caller must retire this exact client before it can submit a file.
    private var pendingRetirement: ContentProviderClient? = null

    @Synchronized
    private fun request(context: Context, file: File, operation: String, signal: CancellationSignal): CVDocumentText {
        signal.throwIfCanceled()
        val uri = Uri.Builder().scheme("content").authority(context.packageName + ".cv_pdf")
            .appendPath(operation).appendQueryParameter("input", file.canonicalPath).apply {
                if (operation == "read") appendQueryParameter("models", context.noBackupFilesDir.canonicalPath)
            }.build()
        retirePreviousWorker()
        val client = checkNotNull(context.contentResolver.acquireUnstableContentProviderClient(uri))
        pendingRetirement = client
        try {
            val descriptor = checkNotNull(client.openFile(uri, "r", signal))
            val bytes = try {
                signal.setOnCancelListener { try { descriptor.close() } catch (_: IOException) {} }
                ParcelFileDescriptor.AutoCloseInputStream(descriptor).use { input ->
                    BoundaryPolicy.readBounded(input, MAX_RESULT_BYTES)
                }
            } finally {
                signal.setOnCancelListener(null)
                descriptor.close()
            }
            try {
                signal.throwIfCanceled()
                val json = JSONObject(CareerReadTransport.utf8(bytes))
                require(json.keys().asSequence().toSet() == setOf("text", "partial", "native", "ocr") &&
                    json.opt("partial") is Boolean && listOf("text", "native", "ocr").all {
                        json.opt(it) is String && BoundaryPolicy.validUnicode(json.getString(it))
                    })
                return CVDocumentText(json.getString("text"), json.getBoolean("partial"),
                    json.getString("native"), json.getString("ocr"))
            } finally {
                bytes.fill(0)
            }
        } finally {
            retirePreviousWorker()
        }
    }

    private fun retirePreviousWorker() {
        val client = pendingRetirement ?: return
        // Death before the descriptor handoff could lose even a valid read.
        try {
            client.call("retire", null, null)
            error("The PDF worker did not retire")
        } catch (_: DeadObjectException) {
            pendingRetirement = null
            client.close()
        }
    }
}

class OreoPDFProvider : ContentProvider() {
    private var verifiedWorkerPid = -1

    override fun onCreate(): Boolean {
        val app = checkNotNull(context)
        val name = app.packageName + ":cv_pdf"
        val pid = Process.myPid()
        val manager = checkNotNull(app.getSystemService(ActivityManager::class.java))
        check(OreoPDF.required && manager.runningAppProcesses.orEmpty().any {
            it.pid == pid && it.uid == Process.myUid() && it.processName == name
        })
        verifiedWorkerPid = pid
        return true
    }

    override fun openFile(uri: Uri, mode: String): ParcelFileDescriptor = openFile(uri, mode, null)

    override fun openFile(uri: Uri, mode: String, signal: CancellationSignal?): ParcelFileDescriptor {
        check(Binder.getCallingUid() == Process.myUid())
        val app = checkNotNull(context)
        require(mode == "r" && uri.authority == app.packageName + ".cv_pdf")
        val input = File(requireNotNull(uri.getQueryParameter("input"))).canonicalFile
        val cache = app.cacheDir.canonicalFile.toPath()
        require(input.toPath().startsWith(cache) && input.isFile &&
            input.name.startsWith("resume-check-") && input.name.endsWith(".pdf") &&
            input.length() in 1L..BoundaryPolicy.MAX_PDF_BYTES.toLong())
        val checkActive: () -> Unit = { if (signal?.isCanceled == true) throw CancellationException() }
        checkActive()
        val document = try {
            when (uri.path) {
                "/validate" -> {
                    ReadablePDF.validateFile(input)
                    CVDocumentText("", false)
                }
                "/read" -> {
                    val models = File(requireNotNull(uri.getQueryParameter("models"))).canonicalFile
                    require(models == app.noBackupFilesDir.canonicalFile || models.toPath().startsWith(cache))
                    val readerContext = object : ContextWrapper(app) {
                        override fun getNoBackupFilesDir(): File = models
                        override fun getCacheDir(): File = checkNotNull(input.parentFile)
                    }
                    // Run before openFile returns so that the native CancellationSignal covers OCR.
                    ReadablePDF.readFile(readerContext, input, checkActive)
                }
                else -> throw IllegalArgumentException("Unknown PDF operation")
            }
        } catch (_: IOException) {
            throw FileNotFoundException("PDF could not be read")
        }
        checkActive()
        val bytes = JSONObject().put("text", document.text).put("partial", document.partial)
            .put("native", document.nativeText).put("ocr", document.ocrText).toString().toByteArray(Charsets.UTF_8)
        check(bytes.size <= OreoPDF.MAX_RESULT_BYTES)
        return openPipeHelper(uri, "application/json", null, bytes) { writer, _, _, _, data ->
            try {
                ParcelFileDescriptor.AutoCloseOutputStream(writer).use { it.write(checkNotNull(data)) }
            } catch (_: IOException) {
                // The private caller closed its read end.
            } finally {
                data?.fill(0)
            }
        }
    }

    override fun call(method: String, arg: String?, extras: Bundle?): Bundle? {
        check(Binder.getCallingUid() == Process.myUid() && method == "retire")
        check(verifiedWorkerPid == Process.myPid())
        Process.killProcess(verifiedWorkerPid)
        error("The PDF worker did not retire")
    }

    override fun query(uri: Uri, projection: Array<out String>?, selection: String?,
        selectionArgs: Array<out String>?, sortOrder: String?): Cursor? = throw UnsupportedOperationException()
    override fun getType(uri: Uri): String? = null
    override fun insert(uri: Uri, values: ContentValues?): Uri? = throw UnsupportedOperationException()
    override fun delete(uri: Uri, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException()
    override fun update(uri: Uri, values: ContentValues?, selection: String?, selectionArgs: Array<out String>?): Int =
        throw UnsupportedOperationException()
}
