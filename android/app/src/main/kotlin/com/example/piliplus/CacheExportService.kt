package com.example.piliplus

import android.app.Service
import android.content.Intent
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.*
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.Executors
import java.util.concurrent.atomic.AtomicBoolean

/** Local-only MP4 remuxer isolated from Flutter's process. */
class CacheExportService : Service() {
    private val executor = Executors.newSingleThreadExecutor()
    private val active = AtomicBoolean(false)
    private val messenger = Messenger(Handler(Looper.getMainLooper()) { msg ->
        val reply = msg.replyTo
        val args = msg.data
        fun respond(ok: Boolean, message: String? = null) {
            val result = Message.obtain(null, 1)
            result.data = Bundle().apply {
                putBoolean("ok", ok)
                putString("error", message)
            }
            try { reply?.send(result) } catch (_: RemoteException) {}
        }
        if (msg.what != 1 || !active.compareAndSet(false, true)) {
            respond(false, "已有媒体封装任务正在运行")
        } else {
            executor.execute {
                var output: File? = null
                try {
                    fun input(key: String): File {
                        val file = File(args.getString(key) ?: error("缺少缓存轨道"))
                        require(file.isAbsolute && file.isFile && file.length() > 0)
                        return file.canonicalFile
                    }
                    val video = input("video")
                    val audio = args.getString("audio")?.let { input("audio") }
                    output = File(args.getString("output") ?: error("缺少输出文件")).canonicalFile
                    val cacheRoot = cacheDir.canonicalFile
                    require(output.path.startsWith(cacheRoot.path + File.separator) && !output.exists())
                    require(output != video && output != audio)
                    LocalCacheMuxer.merge(video, audio, output)
                    require(output.isFile && output.length() > 0)
                    active.set(false)
                    respond(true)
                } catch (t: Throwable) {
                    output?.delete()
                    active.set(false)
                    respond(false, "媒体封装失败（${t.javaClass.simpleName}），原缓存未改变")
                }
            }
        }
        true
    })

    override fun onBind(intent: Intent): IBinder = messenger.binder

    override fun onUnbind(intent: Intent): Boolean {
        // A native operation may not respond to Thread.interrupt(). If the
        // caller times out or closes the app, kill only this private process.
        if (active.get()) android.os.Process.killProcess(android.os.Process.myPid())
        return false
    }

    override fun onDestroy() {
        executor.shutdownNow()
        super.onDestroy()
    }
}

object LocalCacheMuxer {
    private const val MAX_SAMPLE = 64 * 1024 * 1024
    private data class Track(val extractor: MediaExtractor, val outputIndex: Int)

    fun merge(video: File, audio: File?, output: File) {
        val extractors = mutableListOf<MediaExtractor>()
        var muxer: MediaMuxer? = null
        var started = false
        try {
            val writer = MediaMuxer(output.absolutePath, MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            muxer = writer
            fun add(file: File, prefix: String): Track {
                val extractor = MediaExtractor()
                extractors.add(extractor)
                extractor.setDataSource(file.absolutePath)
                require(extractor.drmInitData == null) { "受保护的媒体" }
                val index = (0 until extractor.trackCount).firstOrNull {
                    extractor.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith(prefix) == true
                } ?: error("缺少媒体轨道")
                val format = extractor.getTrackFormat(index)
                extractor.selectTrack(index)
                return Track(extractor, writer.addTrack(format))
            }
            val tracks = mutableListOf(add(video, "video/"))
            if (audio != null) tracks.add(add(audio, "audio/"))
            writer.start()
            started = true
            var buffer = ByteBuffer.allocateDirect(1024 * 1024)
            val info = MediaCodec.BufferInfo()
            val samples = IntArray(tracks.size)
            while (true) {
                // Preserve decode order within each input while interleaving
                // the independent streams by their next available timestamp.
                val next = tracks.indices.filter {
                    tracks[it].extractor.sampleTrackIndex >= 0
                }.minByOrNull { tracks[it].extractor.sampleTime } ?: break
                val track = tracks[next]
                val ex = track.extractor
                val time = ex.sampleTime
                val flags = ex.sampleFlags
                require(time >= 0 && flags and MediaExtractor.SAMPLE_FLAG_ENCRYPTED == 0)
                if (Build.VERSION.SDK_INT >= Build.VERSION_CODES.P) {
                    val size = ex.sampleSize
                    require(size in 1L..MAX_SAMPLE.toLong())
                    if (size > buffer.capacity()) {
                        buffer = ByteBuffer.allocateDirect(size.toInt())
                    }
                } else if (buffer.capacity() < MAX_SAMPLE) {
                    buffer = ByteBuffer.allocateDirect(MAX_SAMPLE)
                }
                buffer.clear()
                val size = ex.readSampleData(buffer, 0)
                require(size > 0 && size <= buffer.capacity())
                val sampleFlag = if (flags and MediaExtractor.SAMPLE_FLAG_SYNC != 0)
                    MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
                info.set(0, size, time, sampleFlag)
                buffer.position(0)
                buffer.limit(size)
                writer.writeSampleData(track.outputIndex, buffer, info)
                samples[next]++
                ex.advance()
            }
            require(samples.all { it > 0 }) { "空媒体轨道" }
            writer.stop()
            started = false
        } finally {
            if (started) try { muxer?.stop() } catch (_: Exception) {}
            try { muxer?.release() } catch (_: Exception) {}
            extractors.forEach { try { it.release() } catch (_: Exception) {} }
        }
    }
}
