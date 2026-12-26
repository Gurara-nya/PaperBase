package com.paperbase.paper_base

import android.Manifest
import android.content.ClipData
import android.content.Intent
import android.content.pm.PackageManager
import android.media.AudioFormat
import android.media.AudioRecord
import android.media.MediaRecorder
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.os.Handler
import android.os.Looper
import android.provider.OpenableColumns
import android.provider.Settings
import android.widget.Toast
import androidx.core.app.ActivityCompat
import androidx.core.content.ContextCompat
import androidx.core.content.FileProvider
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.ByteArrayOutputStream
import java.io.File
import java.util.ArrayDeque
import java.util.concurrent.Executors
import kotlin.math.sqrt

class MainActivity : FlutterActivity() {
    companion object {
        private const val CHANNEL = "paperbase/platform"
        private const val LUMINA_PACKAGE = "com.luminapdf.lumina_pdf"
        private const val REQ_RECORD_AUDIO = 4201
    }

    private val worker = Executors.newSingleThreadExecutor()
    private val main = Handler(Looper.getMainLooper())
    private val pending = ArrayDeque<String>()
    private var channel: MethodChannel? = null
    private var ready = false
    private var delivering = false

    private val audioLock = Any()
    private val pcmBuffer = ByteArrayOutputStream()
    @Volatile private var latestAudioLevel: Double = 0.0
    @Volatile private var isCapturingAudio = false
    private var audioRecord: AudioRecord? = null
    private var audioThread: Thread? = null
    private var pendingMicResult: MethodChannel.Result? = null

    override fun popSystemNavigator(): Boolean = moveTaskToBack(true)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val ch = MethodChannel(flutterEngine.dartExecutor.binaryMessenger, CHANNEL)
        channel = ch
        ch.setMethodCallHandler { call, result ->
            when (call.method) {
                "ready" -> {
                    ready = true
                    result.success(null)
                    main.post(::deliverNext)
                }
                "isLuminaInstalled" -> {
                    result.success(isLuminaInstalled())
                }
                "openInLumina" -> {
                    val path = call.argument<String>("path") ?: ""
                    val title = call.argument<String>("title") ?: "PDF"
                    val page = call.argument<Int>("page")
                    val quote = call.argument<String>("quote")
                    val marks = call.argument<String>("paperbaseMarks")
                    result.success(openInLumina(path, title, page, quote, marks))
                }
                "ensureStorageAccess" -> {
                    result.success(ensureStorageAccess())
                }
                "shareFile" -> {
                    val path = call.argument<String>("path") ?: ""
                    val title = call.argument<String>("title") ?: "分享论文"
                    val mimeType = call.argument<String>("mimeType") ?: "application/pdf"
                    result.success(shareFile(path, title, mimeType))
                }
                "shareText" -> {
                    val text = call.argument<String>("text") ?: ""
                    val title = call.argument<String>("title") ?: "分享笔记"
                    result.success(shareText(text, title))
                }
                "installApk" -> {
                    val path = call.argument<String>("path") ?: ""
                    result.success(installApk(path))
                }
                "startVoiceCapture" -> {
                    startVoiceCapture(result)
                }
                "pollVoiceCapture" -> {
                    result.success(pollVoiceCapture())
                }
                "stopVoiceCapture" -> {
                    result.success(stopVoiceCapture())
                }
                else -> result.notImplemented()
            }
        }
        enqueueIntent(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        setIntent(intent)
        enqueueIntent(intent)
    }

    override fun cleanUpFlutterEngine(flutterEngine: FlutterEngine) {
        channel?.setMethodCallHandler(null)
        channel = null
        ready = false
        super.cleanUpFlutterEngine(flutterEngine)
    }

    override fun onDestroy() {
        stopVoiceCapture()
        worker.shutdown()
        super.onDestroy()
    }

    override fun onRequestPermissionsResult(
        requestCode: Int,
        permissions: Array<out String>,
        grantResults: IntArray,
    ) {
        super.onRequestPermissionsResult(requestCode, permissions, grantResults)
        if (requestCode == REQ_RECORD_AUDIO) {
            val pendingRes = pendingMicResult
            pendingMicResult = null
            if (grantResults.isNotEmpty() && grantResults[0] == PackageManager.PERMISSION_GRANTED) {
                pendingRes?.success(beginAudioRecordLoop())
            } else {
                pendingRes?.success(false)
            }
        }
    }

    private fun startVoiceCapture(result: MethodChannel.Result) {
        if (ContextCompat.checkSelfPermission(this, Manifest.permission.RECORD_AUDIO) !=
            PackageManager.PERMISSION_GRANTED
        ) {
            pendingMicResult = result
            ActivityCompat.requestPermissions(
                this,
                arrayOf(Manifest.permission.RECORD_AUDIO),
                REQ_RECORD_AUDIO,
            )
            return
        }
        result.success(beginAudioRecordLoop())
    }

    private fun beginAudioRecordLoop(): Boolean {
        stopVoiceCapture()
        val sampleRate = 16000
        val minBuf = AudioRecord.getMinBufferSize(
            sampleRate,
            AudioFormat.CHANNEL_IN_MONO,
            AudioFormat.ENCODING_PCM_16BIT,
        )
        if (minBuf <= 0) return false
        return try {
            val rec = AudioRecord(
                MediaRecorder.AudioSource.MIC,
                sampleRate,
                AudioFormat.CHANNEL_IN_MONO,
                AudioFormat.ENCODING_PCM_16BIT,
                minBuf * 2,
            )
            if (rec.state != AudioRecord.STATE_INITIALIZED) {
                rec.release()
                return false
            }
            synchronized(audioLock) {
                pcmBuffer.reset()
                latestAudioLevel = 0.0
            }
            rec.startRecording()
            audioRecord = rec
            isCapturingAudio = true
            audioThread = Thread {
                val shorts = ShortArray(1600)
                while (isCapturingAudio) {
                    val n = rec.read(shorts, 0, shorts.size)
                    if (n > 0) {
                        var sumSq = 0.0
                        val bytes = ByteArray(n * 2)
                        for (i in 0 until n) {
                            val s = shorts[i].toInt()
                            bytes[i * 2] = (s and 0xFF).toByte()
                            bytes[i * 2 + 1] = ((s shr 8) and 0xFF).toByte()
                            val norm = s / 32768.0
                            sumSq += norm * norm
                        }
                        val rms = (sqrt(sumSq / n) * 5.2).coerceIn(0.0, 1.0)
                        synchronized(audioLock) {
                            pcmBuffer.write(bytes)
                            latestAudioLevel = rms
                        }
                    }
                }
            }.apply {
                isDaemon = true
                start()
            }
            true
        } catch (_: SecurityException) {
            false
        } catch (_: Exception) {
            false
        }
    }

    private fun pollVoiceCapture(): Map<String, Any> {
        synchronized(audioLock) {
            val data = pcmBuffer.toByteArray()
            pcmBuffer.reset()
            return mapOf(
                "pcm" to data,
                "level" to latestAudioLevel,
            )
        }
    }

    private fun stopVoiceCapture(): ByteArray {
        isCapturingAudio = false
        try {
            audioThread?.join(250)
        } catch (_: Exception) {}
        audioThread = null
        try {
            audioRecord?.stop()
        } catch (_: Exception) {}
        try {
            audioRecord?.release()
        } catch (_: Exception) {}
        audioRecord = null
        synchronized(audioLock) {
            val tail = pcmBuffer.toByteArray()
            pcmBuffer.reset()
            latestAudioLevel = 0.0
            return tail
        }
    }

    private fun installApk(path: String): Boolean {
        val file = File(path)
        if (!file.isFile) return false
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.O &&
            !packageManager.canRequestPackageInstalls()
        ) {
            return try {
                startActivity(
                    Intent(
                        Settings.ACTION_MANAGE_UNKNOWN_APP_SOURCES,
                        Uri.parse("package:$packageName"),
                    ),
                )
                false
            } catch (_: Exception) {
                false
            }
        }
        return try {
            val uri = FileProvider.getUriForFile(
                this,
                "$packageName.fileprovider",
                file,
            )
            val install = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/vnd.android.package-archive")
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION or Intent.FLAG_ACTIVITY_NEW_TASK)
            }
            startActivity(install)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun isLuminaInstalled(): Boolean = try {
        if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
            packageManager.getPackageInfo(
                LUMINA_PACKAGE,
                PackageManager.PackageInfoFlags.of(0),
            )
        } else {
            @Suppress("DEPRECATION")
            packageManager.getPackageInfo(LUMINA_PACKAGE, 0)
        }
        true
    } catch (_: Exception) {
        false
    }

    private fun ensureStorageAccess(): Boolean {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) {
            return true
        }
        if (Environment.isExternalStorageManager()) {
            return true
        }
        return try {
            val intent = Intent(
                Settings.ACTION_MANAGE_APP_ALL_FILES_ACCESS_PERMISSION,
                Uri.parse("package:$packageName"),
            )
            startActivity(intent)
            false
        } catch (_: Exception) {
            try {
                startActivity(Intent(Settings.ACTION_MANAGE_ALL_FILES_ACCESS_PERMISSION))
            } catch (_: Exception) {}
            false
        }
    }

    private fun openInLumina(
        path: String,
        title: String,
        page: Int?,
        quote: String?,
        paperbaseMarks: String?,
    ): Boolean {
        val file = File(path)
        if (!file.isFile || !isLuminaInstalled()) return false
        return try {
            val uri = FileProvider.getUriForFile(
                this,
                "$packageName.fileprovider",
                file,
            )
            val view = Intent(Intent.ACTION_VIEW).apply {
                setDataAndType(uri, "application/pdf")
                setPackage(LUMINA_PACKAGE)
                clipData = ClipData.newRawUri(title, uri)
                if (page != null && page > 0) {
                    putExtra("page_number", page)
                }
                if (!quote.isNullOrBlank()) {
                    putExtra("quote", quote)
                }
                if (!paperbaseMarks.isNullOrBlank()) {
                    putExtra("paperbase_marks", paperbaseMarks)
                }
                addFlags(
                    Intent.FLAG_GRANT_READ_URI_PERMISSION or
                        Intent.FLAG_GRANT_WRITE_URI_PERMISSION or
                        Intent.FLAG_ACTIVITY_NEW_TASK,
                )
            }
            startActivity(view)
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun shareFile(path: String, title: String, mimeType: String): Boolean {
        val file = File(path)
        if (!file.isFile) return false
        return try {
            val uri = FileProvider.getUriForFile(
                this,
                "$packageName.fileprovider",
                file,
            )
            val send = Intent(Intent.ACTION_SEND).apply {
                type = mimeType
                putExtra(Intent.EXTRA_SUBJECT, title)
                putExtra(Intent.EXTRA_TITLE, title)
                putExtra(Intent.EXTRA_STREAM, uri)
                clipData = ClipData.newRawUri(title, uri)
                addFlags(Intent.FLAG_GRANT_READ_URI_PERMISSION)
            }
            startActivity(Intent.createChooser(send, title))
            true
        } catch (_: Exception) {
            false
        }
    }

    private fun shareText(text: String, title: String): Boolean = try {
        val send = Intent(Intent.ACTION_SEND).apply {
            type = "text/plain"
            putExtra(Intent.EXTRA_SUBJECT, title)
            putExtra(Intent.EXTRA_TITLE, title)
            putExtra(Intent.EXTRA_TEXT, text)
        }
        startActivity(Intent.createChooser(send, title))
        true
    } catch (_: Exception) {
        false
    }

    private fun enqueueIntent(intent: Intent?) {
        val uris: List<Uri> = when (intent?.action) {
            Intent.ACTION_VIEW -> listOfNotNull(intent.data)
            Intent.ACTION_SEND -> listOfNotNull(
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableExtra(Intent.EXTRA_STREAM, Uri::class.java)
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableExtra(Intent.EXTRA_STREAM)
                },
            )
            Intent.ACTION_SEND_MULTIPLE ->
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.TIRAMISU) {
                    intent.getParcelableArrayListExtra(Intent.EXTRA_STREAM, Uri::class.java)
                        ?: emptyList()
                } else {
                    @Suppress("DEPRECATION")
                    intent.getParcelableArrayListExtra<Uri>(Intent.EXTRA_STREAM)
                        ?: emptyList()
                }
            else -> emptyList()
        }
        if (uris.isEmpty()) return
        for (uri in uris) {
            worker.execute {
                try {
                    val staged = stageIncomingUri(uri)
                    if (staged != null) {
                        main.post {
                            if (!isDestroyed) {
                                pending.addLast(staged)
                                deliverNext()
                            }
                        }
                    }
                } catch (_: Exception) {
                    main.post {
                        if (!isDestroyed) {
                            Toast.makeText(this, "无法读取传入的 PDF", Toast.LENGTH_SHORT).show()
                        }
                    }
                }
            }
        }
    }

    private fun stageIncomingUri(uri: Uri): String? {
        if (uri.scheme == "file") {
            return uri.path
        }
        val incomingDir = File(cacheDir, "incoming").apply { mkdirs() }
        val rawName = displayName(uri)
            ?.replace(Regex("[\\\\/:*?\"<>|\\p{Cntrl}]"), "_")
            ?.trim()
            ?.take(80)
            ?.takeIf { it.isNotEmpty() }
            ?: "paper.pdf"
        val safeName = if (rawName.endsWith(".pdf", ignoreCase = true) ||
            rawName.endsWith(".bib", ignoreCase = true)
        ) rawName else "$rawName.pdf"
        val target = File(incomingDir, "${System.nanoTime()}-$safeName")
        val stream = contentResolver.openInputStream(uri) ?: return null
        stream.buffered().use { input ->
            target.outputStream().buffered().use { output ->
                input.copyTo(output, 64 * 1024)
            }
        }
        return target.absolutePath
    }

    private fun displayName(uri: Uri): String? = try {
        contentResolver.query(uri, arrayOf(OpenableColumns.DISPLAY_NAME), null, null, null)?.use {
            if (it.moveToFirst()) it.getString(0) else null
        }
    } catch (_: Exception) {
        null
    }

    private fun deliverNext() {
        val outbound = channel ?: return
        if (!ready || delivering || pending.isEmpty()) return
        val nextPath = pending.removeFirst()
        delivering = true
        outbound.invokeMethod("openFile", nextPath, object : MethodChannel.Result {
            private fun done() {
                delivering = false
                deliverNext()
            }
            override fun success(result: Any?) = done()
            override fun error(code: String, message: String?, details: Any?) = done()
            override fun notImplemented() = done()
        })
    }
}
