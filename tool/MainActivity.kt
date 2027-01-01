package io.danmasnag.danmasnag

import android.content.ContentValues
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.media.MediaCodec
import android.net.Uri
import android.os.Build
import android.os.Environment
import android.provider.MediaStore
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.Executors

class MainActivity : FlutterActivity() {
    private val worker = Executors.newSingleThreadExecutor()
    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "io.danmasnag/media")
            .setMethodCallHandler { call, result ->
                when (call.method) {
                    "appSupportPath" -> result.success(filesDir.absolutePath)
                    "startupReady" -> {
                        Log.i("DanmaSnag", "DANMASNAG_UI_READY")
                        result.success(null)
                    }
                    "mux" -> worker.execute {
                        try {
                            merge(checkedFile(call.argument<String>("video")!!), checkedFile(call.argument<String>("audio")!!), checkedFile(call.argument<String>("output")!!))
                            runOnUiThread { result.success(null) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("MUX", "音视频封装失败：${e.message ?: e.javaClass.simpleName}", null) }
                        }
                    }
                    "export" -> worker.execute {
                        try {
                            val count = export(checkedFile(call.argument<String>("directory")!!), call.argument<String>("name")!!, call.argument<String>("stem") ?: "video")
                            runOnUiThread { result.success(count) }
                        } catch (e: Exception) {
                            runOnUiThread { result.error("EXPORT", e.message, null) }
                        }
                    }
                    else -> result.notImplemented()
                }
            }
    }
    private fun checkedFile(path: String): File {
        val f = File(path).canonicalFile
        val allowed = File(applicationInfo.dataDir).canonicalFile
        require(f.path.startsWith(allowed.path + File.separator)) { "路径无效" }
        return f
    }
    private fun merge(video: File, audio: File, out: File) {
        val extractors = listOf(MediaExtractor(), MediaExtractor())
        var muxer: MediaMuxer? = null
        var started = false
        try {
            extractors[0].setDataSource(video.path)
            extractors[1].setDataSource(audio.path)
            val m = MediaMuxer(out.path, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            muxer = m
            val ids = extractors.mapIndexed { i, ex ->
                val prefix = if (i == 0) "video/" else "audio/"
                val index = (0 until ex.trackCount).firstOrNull { ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith(prefix) == true }
                    ?: error("缺少媒体轨道")
                val format = ex.getTrackFormat(index)
                ex.selectTrack(index)
                m.addTrack(format)
            }
            m.start()
            started = true
            val buffer = ByteBuffer.allocateDirect(16 * 1024 * 1024)
            val info = MediaCodec.BufferInfo()
            val base = extractors.map { it.sampleTime.coerceAtLeast(0) }.minOrNull() ?: 0L
            while (true) {
                val idx = extractors.indices.filter { extractors[it].sampleTime >= 0 }.minByOrNull { extractors[it].sampleTime } ?: break
                val ex = extractors[idx]
                buffer.clear()
                val size = ex.readSampleData(buffer, 0)
                if (size < 0) break
                require(size <= buffer.capacity()) { "媒体帧过大" }
                require((ex.sampleFlags and MediaExtractor.SAMPLE_FLAG_ENCRYPTED) == 0) { "不支持加密媒体" }
                val flags = if ((ex.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC) != 0) MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
                info.set(0, size, (ex.sampleTime - base).coerceAtLeast(0), flags)
                m.writeSampleData(ids[idx], buffer, info)
                ex.advance()
            }
            m.stop()
            started = false
        } catch(e: Exception) {
            if (started) try { muxer?.stop() } catch (_: Exception) {}
            out.delete()
            throw e
        } finally {
            try { muxer?.release() } catch (_: Exception) {}
            extractors.forEach { try { it.release() } catch (_: Exception) {} }
        }
    }
    private fun export(src: File, name: String, stem: String): Map<String, Any> {
        require(Build.VERSION.SDK_INT >= 29) { "需要 Android 10 或更高版本" }
        require(src.isDirectory)
        val clean = name.split("/").filter { it.isNotBlank() && it != "." && it != ".." }.take(7).joinToString("/") { it.replace(Regex("[/\\\\:*?\"<>|]"), "_").take(75) }.ifBlank { "video" }
        val folder = "${Environment.DIRECTORY_DOWNLOADS}/DanmaSnag/${clean}_${System.currentTimeMillis()}"
        val inserted = mutableListOf<Uri>()
        try {
            src.walkTopDown().filter { it.isFile && !it.name.startsWith(".") && !it.name.endsWith(".part") && !it.name.endsWith(".resume.json") }.forEach { file ->
                require(file.canonicalPath.startsWith(src.canonicalPath + File.separator))
                val rel = file.relativeTo(src).parent?.let { "/$it" } ?: ""
                val mime = when (file.extension.lowercase()) {
                    "mp4" -> "video/mp4"
                    "flv" -> "video/x-flv"
                    "m4a" -> "audio/mp4"
                    "jpg", "jpeg" -> "image/jpeg"
                    "json" -> "application/json"
                    "xml" -> "application/xml"
                    "srt", "vtt", "ass", "txt" -> "text/plain"
                    else -> "application/octet-stream"
                }
                val values = ContentValues().apply {
                    val display = if (file.parentFile == src) when (file.nameWithoutExtension) {
                        "video", "audio" -> "$stem.${file.extension}"
                        "cover", "danmaku", "info" -> "$stem.${file.name}"
                        else -> file.name
                    } else file.name
                    put(MediaStore.Downloads.DISPLAY_NAME, display)
                    put(MediaStore.Downloads.MIME_TYPE, mime)
                    put(MediaStore.Downloads.RELATIVE_PATH, folder + rel)
                    put(MediaStore.Downloads.IS_PENDING, 1)
                }
                val uri = contentResolver.insert(MediaStore.Downloads.EXTERNAL_CONTENT_URI, values) ?: error("无法创建文件")
                inserted.add(uri)
                contentResolver.openOutputStream(uri)?.use { output -> file.inputStream().use { it.copyTo(output) } } ?: error("无法写入文件")
                contentResolver.update(uri, ContentValues().apply { put(MediaStore.Downloads.IS_PENDING, 0) }, null, null)
            }
            return mapOf("path" to folder, "count" to inserted.size)
        } catch(e: Exception) {
            inserted.forEach { try { contentResolver.delete(it, null, null) } catch (_: Exception) {} }
            throw e
        }
    }
    override fun onDestroy() { worker.shutdown(); super.onDestroy() }
}
