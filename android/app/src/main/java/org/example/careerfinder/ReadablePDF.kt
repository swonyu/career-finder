package org.example.careerfinder

import android.annotation.SuppressLint
import android.content.Context
import android.graphics.Bitmap
import android.graphics.Color
import android.graphics.Rect
import android.graphics.pdf.PdfRenderer
import android.graphics.pdf.PdfRendererPreV
import android.os.Build
import android.os.ParcelFileDescriptor
import android.os.ext.SdkExtensions
import com.googlecode.tesseract.android.TessBaseAPI
import kotlinx.coroutines.CancellationException
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.currentCoroutineContext
import kotlinx.coroutines.ensureActive
import kotlinx.coroutines.withContext
import java.io.File
import java.nio.file.Files
import java.nio.file.StandardCopyOption
import java.security.MessageDigest
import kotlin.math.sqrt

internal data class CVDocumentText(
    val text: String,
    val partial: Boolean,
    val nativeText: String = "",
    val ocrText: String = ""
)

internal object ReadablePDF {
    private const val MAX_PAGES = 12
    private const val MAX_TEXT = 8_000
    private const val MAX_LINES = 120
    private const val MAX_OCR_EDGE = 2_600
    private const val MAX_OCR_PIXELS = 4_000_000
    private const val UNREADABLE = "This PDF could not be opened as a readable document. Choose an unencrypted PDF with at least one page. Your previous résumé is kept."

    fun validate(context: Context, bytes: ByteArray) {
        withPDFFile(context, bytes) { file ->
            if (OreoPDF.required) OreoPDF.validate(context, file) else validateFile(file)
        }
    }

    internal fun validateFile(file: File) {
        withRenderer(file) { renderer -> validateFirstPage(renderer) }
    }

    suspend fun read(context: Context, bytes: ByteArray): CVDocumentText = withContext(Dispatchers.IO) {
        val coroutine = currentCoroutineContext()
        coroutine.ensureActive()
        withPDFFile(context, bytes) { file ->
            if (OreoPDF.required) OreoPDF.read(context, file)
            else readFile(context, file) { coroutine.ensureActive() }
        }
    }

    internal fun readFile(context: Context, file: File, checkActive: () -> Unit): CVDocumentText =
        withRenderer(file) { renderer ->
            validateFirstPage(renderer)
            withExtensionText(file) { extensionText ->
                var ocr: TessBaseAPI? = null
                var triedOCR = false
                val count = minOf(renderer.pageCount, MAX_PAGES)
                val pages = Array(count) { "" }
                val nativePages = Array(count) { "" }
                val ocrPages = Array(count) { "" }
                var partial = renderer.pageCount > count
                try {
                    for (index in pages.indices) {
                        checkActive()
                        try {
                            renderer.openPage(index).use { page ->
                                val native = when {
                                    Build.VERSION.SDK_INT >= 35 -> nativeText(page)
                                    extensionText != null -> extensionText(index)
                                    else -> CVDocumentText("", false)
                                }
                                val selectable = native.text.replace('\u000C', ' ').lineSequence().filter { line ->
                                    line.none { it == '\uFFFD' || Character.getType(it) == Character.PRIVATE_USE.toInt() }
                                }.joinToString("\n")
                                nativePages[index] = selectable
                                pages[index] = selectable
                                partial = partial || native.partial || selectable != native.text
                                checkActive()
                                // Untagged images can coexist with a full native text layer.
                                if (!triedOCR) {
                                    triedOCR = true
                                    ocr = openOCR(context)
                                }
                                val engine = ocr
                                val recognized = if (engine == null) CVDocumentText("", true) else
                                    recognize(page, engine, checkActive)
                                val scanned = recognized.text.replace('\u000C', ' ')
                                ocrPages[index] = scanned
                                val combined = mergePage(selectable, scanned)
                                pages[index] = combined.text
                                partial = partial || recognized.partial || combined.partial
                            }
                        } catch (cancelled: CancellationException) {
                            throw cancelled
                        } catch (_: Exception) {
                            partial = true
                        }
                    }
                    checkActive()
                    // Keep failed/empty page slots in each source for matching reference cutoffs.
                    CVDocumentText(pages.filter(String::isNotBlank).joinToString("\n\n"), partial,
                        nativeText = pageStream(nativePages), ocrText = pageStream(ocrPages))
                } finally {
                    ocr?.recycle()
                }
            }
        }

    private fun pageStream(pages: Array<String>): String =
        if (pages.all(String::isBlank)) "" else pages.joinToString("\n\u000C\n")

    private inline fun <T> withPDFFile(context: Context, bytes: ByteArray, block: (File) -> T): T {
        // The public byte entry point keeps the same size and PDF-signature checks.
        BoundaryPolicy.readPDF(bytes.inputStream()).fill(0)
        val file = File.createTempFile("resume-check-", ".pdf", context.cacheDir)
        try {
            file.outputStream().use { it.write(bytes) }
            return block(file)
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (error: Exception) {
            throw IllegalArgumentException(UNREADABLE, error)
        } finally {
            file.delete()
        }
    }

    private inline fun <T> withRenderer(file: File, block: (PdfRenderer) -> T): T =
        ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY).use { descriptor ->
            PdfRenderer(descriptor).use(block)
        }

    private fun validateFirstPage(renderer: PdfRenderer) {
        require(renderer.pageCount > 0)
        renderer.openPage(0).use { page ->
            require(page.width > 0 && page.height > 0)
            val bitmap = Bitmap.createBitmap(96, 96, Bitmap.Config.ARGB_8888)
            try {
                bitmap.eraseColor(Color.WHITE)
                page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            } finally {
                bitmap.recycle()
            }
        }
    }

    @androidx.annotation.RequiresApi(35)
    private fun nativeText(page: PdfRenderer.Page): CVDocumentText = try {
        boundedLines(page.textContents.asSequence().map { it.text }, MAX_TEXT, MAX_LINES)
    } catch (_: RuntimeException) {
        // The independent raster path can still read this page.
        CVDocumentText("", false)
    }

    private fun <T> withExtensionText(file: File, block: (((Int) -> CVDocumentText)?) -> T): T {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.S || Build.VERSION.SDK_INT >= 35) return block(null)
        if (SdkExtensions.getExtensionVersion(Build.VERSION_CODES.S) < 13) return block(null)
        return withPreVText(file, block)
    }

    @SuppressLint("NewApi") // The sole caller checks the S module at extension level 13.
    private fun <T> withPreVText(file: File, block: (((Int) -> CVDocumentText)?) -> T): T {
        // Keep the extension type out of any method signature reached on older devices.
        // The standard renderer owns validation and OCR rasterization on every API.
        val descriptor = ParcelFileDescriptor.open(file, ParcelFileDescriptor.MODE_READ_ONLY)
        return descriptor.use {
            val renderer = try { PdfRendererPreV(descriptor) } catch (_: Exception) { null }
            if (renderer == null) return@use block(null)
            renderer.use { ext ->
                block { index ->
                    try {
                        ext.openPage(index).use { page ->
                            boundedLines(page.textContents.asSequence().map { it.text }, MAX_TEXT, MAX_LINES)
                        }
                    } catch (_: RuntimeException) {
                        CVDocumentText("", false)
                    }
                }
            }
        }
    }

    private fun recognize(page: PdfRenderer.Page, engine: TessBaseAPI, checkActive: () -> Unit): CVDocumentText {
        val w = page.width.toDouble()
        val h = page.height.toDouble()
        require(w > 0 && h > 0)
        val scale = minOf(MAX_OCR_EDGE / maxOf(w, h), sqrt(MAX_OCR_PIXELS / (w * h)))
        val width = (w * scale).toInt().coerceAtLeast(1)
        val height = (h * scale).toInt().coerceAtLeast(1)
        val bitmap = Bitmap.createBitmap(width, height, Bitmap.Config.ARGB_8888)
        try {
            bitmap.eraseColor(Color.WHITE)
            page.render(bitmap, null, null, PdfRenderer.Page.RENDER_MODE_FOR_DISPLAY)
            checkActive()
            engine.setPageSegMode(TessBaseAPI.PageSegMode.PSM_AUTO)
            engine.setImage(bitmap)
            val result = engine.getUTF8Text().orEmpty()
            val lines = mutableListOf<Pair<Rect, String>>()
            val iterator = engine.getResultIterator()
            var partial = false
            if (iterator != null) try {
                iterator.begin()
                var seen = 0
                do {
                    val level = TessBaseAPI.PageIteratorLevel.RIL_TEXTLINE
                    val text = iterator.getUTF8Text(level).orEmpty().trim()
                    val box = iterator.getBoundingBox(level)
                    if (text.isNotBlank() && box.size == 4 && box[0] < box[2] && box[1] < box[3])
                        lines.add(Rect(box[0], box[1], box[2], box[3]) to text)
                    seen++
                } while (seen < 80 && iterator.next(TessBaseAPI.PageIteratorLevel.RIL_TEXTLINE))
                partial = seen >= 80
            } finally { iterator.delete() }
            engine.clear()
            val bands = rasterLines(bitmap)
            partial = partial || bands.size > 80
            for (box in bands.take(80)) {
                checkActive()
                if (lines.any { (known, _) ->
                    val overlap = minOf(known.right, box.right) - maxOf(known.left, box.left)
                    known.top < box.bottom && known.bottom > box.top && overlap >= box.width() * 0.8
                }) continue
                val left = (box.left - 12).coerceAtLeast(0)
                val top = (box.top - 12).coerceAtLeast(0)
                val right = (box.right + 12).coerceAtMost(bitmap.width)
                val bottom = (box.bottom + 12).coerceAtMost(bitmap.height)
                val line = Bitmap.createBitmap(bitmap, left, top, right - left, bottom - top)
                try {
                    engine.setPageSegMode(TessBaseAPI.PageSegMode.PSM_RAW_LINE)
                    engine.setImage(line)
                    val text = engine.getUTF8Text().orEmpty().trim()
                    if (text.isNotBlank()) lines.add(box to text)
                } finally { try { engine.clear() } finally { if (line !== bitmap) line.recycle() } }
                if (lines.size >= 80) { partial = true; break }
            }
            checkActive()
            val ordered = if (lines.isEmpty()) result else lines.sortedWith(compareBy({ it.first.top }, { it.first.left }))
                .joinToString("\n") { it.second }
            return boundedLines(sequenceOf(ordered), 4_000, 80).let { it.copy(partial = partial || it.partial) }
        } catch (cancelled: CancellationException) {
            throw cancelled
        } catch (_: Exception) {
            return CVDocumentText("", true)
        } finally {
            try { engine.clear() } finally { bitmap.recycle() }
        }
    }

    private fun rasterLines(bitmap: Bitmap): List<Rect> {
        val bands = mutableListOf<Rect>()
        val row = IntArray(bitmap.width)
        // ponytail: horizontal bands recover missed print lines; use a layout model if overlapping columns need it.
        for (y in 0 until bitmap.height) {
            bitmap.getPixels(row, 0, bitmap.width, 0, y, bitmap.width, 1)
            var left = bitmap.width
            var right = -1
            for (x in row.indices) {
                val p = row[x]
                val luminance = ((p ushr 16 and 255) * 77 + (p ushr 8 and 255) * 150 + (p and 255) * 29)
                if (luminance < 180 * 256) { left = minOf(left, x); right = x }
            }
            if (right - left < 6) continue
            val previous = bands.lastOrNull()
            if (previous != null && y - previous.bottom <= 6) {
                previous.left = minOf(previous.left, left); previous.right = maxOf(previous.right, right + 1)
                previous.bottom = y + 1
            } else bands.add(Rect(left, y, right + 1, y + 1))
        }
        return bands.filter { it.height() in 8..200 && it.width() >= 16 }
    }

    private fun mergePage(native: String, recognized: String): CVDocumentText {
        if (native.isBlank()) return CVDocumentText(recognized, recognized.isBlank())
        if (recognized.isBlank()) return CVDocumentText(native, true)
        // The combined view is for plain-text callers. Profile merging consumes the separate streams.
        return boundedLines((native.lineSequence() + recognized.lineSequence()).map(String::trim).distinct(), MAX_TEXT, MAX_LINES)
    }

    private fun boundedLines(parts: Sequence<String>, maxChars: Int, maxLines: Int): CVDocumentText {
        val result = StringBuilder()
        var lines = 0
        for (block in parts) {
            for (line in block.lineSequence()) {
                if (line.isBlank()) continue
                if (lines >= maxLines) return CVDocumentText(result.toString(), true)
                val remaining = maxChars - result.length - if (lines > 0) 1 else 0
                if (remaining <= 0) return CVDocumentText(result.toString(), true)
                if (lines > 0) result.append('\n')
                var end = minOf(line.length, remaining)
                if (end < line.length && end > 0 && Character.isHighSurrogate(line[end - 1])) end -= 1
                result.append(line, 0, end)
                lines += 1
                if (end < line.length) return CVDocumentText(result.toString(), true)
            }
        }
        return CVDocumentText(result.toString(), false)
    }

    private data class Model(val name: String, val size: Long, val sha256: String)
    private val models = listOf(
        Model("ara.traineddata", 1_432_056, "e3206d3dc87fd50c24a0fb9f01838615911d25168f4e64415244b67d2bb3e729"),
        Model("eng.traineddata", 4_113_088, "7d4322bd2a7749724879683fc3912cb542f19906c83bcc1a52132556427170b2")
    )

    private fun openOCR(context: Context): TessBaseAPI? {
        var engine: TessBaseAPI? = null
        try {
            val root = File(context.noBackupFilesDir, "cv-ocr-4.1.0")
            val data = File(root, "tessdata")
            check(data.mkdirs() || data.isDirectory)
            for (model in models) installModel(context, data, model)
            engine = TessBaseAPI()
            check(engine.init(root.absolutePath, "eng+ara", TessBaseAPI.OEM_LSTM_ONLY))
            engine.setPageSegMode(TessBaseAPI.PageSegMode.PSM_AUTO)
            return engine
        } catch (_: Exception) {
            engine?.recycle()
            return null
        } catch (_: LinkageError) {
            // A device missing a compatible native binary can still use native PDF text.
            engine?.recycle()
            return null
        }
    }

    private fun installModel(context: Context, directory: File, model: Model) {
        val target = File(directory, model.name)
        if (matches(target, model)) return
        val staged = File.createTempFile("model-", ".tmp", directory)
        try {
            context.assets.open("cv-ocr/" + model.name).use { source ->
                staged.outputStream().use { output -> source.copyTo(output) }
            }
            check(matches(staged, model))
            Files.move(staged.toPath(), target.toPath(), StandardCopyOption.ATOMIC_MOVE, StandardCopyOption.REPLACE_EXISTING)
        } finally {
            staged.delete()
        }
    }

    private fun matches(file: File, model: Model): Boolean {
        if (!file.isFile || file.length() != model.size) return false
        val digest = MessageDigest.getInstance("SHA-256")
        file.inputStream().use { input ->
            val buffer = ByteArray(DEFAULT_BUFFER_SIZE)
            while (true) {
                val read = input.read(buffer)
                if (read < 0) break
                digest.update(buffer, 0, read)
            }
        }
        return digest.digest().joinToString("") { "%02x".format(it) } == model.sha256
    }
}
