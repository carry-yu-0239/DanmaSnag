package io.danmasnag.danmasnag

import android.content.ContentValues
import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.*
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
                    "mux" -> {
                        val b=Bundle().apply{
                            putString("video",call.argument<String>("video"))
                            putString("audio",call.argument<String>("audio"))
                            putString("output",call.argument<String>("output"))
                        }
                        isolatedMedia(1,b,result)
                    }
                    "ffmpeg" -> {
                        val b=Bundle().apply{putStringArrayList("args",ArrayList(call.argument<List<String>>("args")?:emptyList()))}
                        isolatedMedia(2,b,result)
                    }
                    "sessionRead", "sessionWrite", "sessionDelete" -> worker.execute{
                        try{
                            val store=SecureSessionStore(this)
                            val value=when(call.method){
                                "sessionRead"->store.read()
                                "sessionWrite"->{store.write(call.argument<String>("value")?:error("登录态不能为空"));null}
                                else->{store.delete();null}
                            }
                            runOnUiThread{result.success(value)}
                        }catch(t:Throwable){runOnUiThread{result.error("SECURE_STORAGE","登录态存储失败 ("+t.javaClass.simpleName+")",null)}}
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
    private fun isolatedMedia(what:Int, args:Bundle, result:MethodChannel.Result){
        val handler=Handler(Looper.getMainLooper())
        var done=false
        var bound=false
        lateinit var connection:ServiceConnection
        lateinit var timeout:Runnable
        fun finish(ok:Boolean,error:String?=null){
            if(done)return
            done=true;handler.removeCallbacks(timeout)
            if(bound)try{unbindService(connection)}catch(_:Exception){}
            if(ok)result.success(null)else result.error("MEDIA_WORKER",error?:"独立封装进程异常退出，原始轨道已保留",null)
        }
        timeout=Runnable{finish(false,"媒体封装超时，原始轨道已保留")}
        val reply=Messenger(Handler(Looper.getMainLooper()){msg->
            finish(msg.data.getBoolean("ok"),msg.data.getString("error"));true
        })
        connection=object:ServiceConnection{
            override fun onServiceConnected(name:ComponentName,binder:IBinder){
                try{
                    val message=Message.obtain(null,what)
                    message.data=args;message.replyTo=reply
                    Messenger(binder).send(message)
                }catch(_:Exception){finish(false)}
            }
            override fun onServiceDisconnected(name:ComponentName){finish(false)}
            override fun onBindingDied(name:ComponentName){finish(false)}
            override fun onNullBinding(name:ComponentName){finish(false)}
        }
        try{
            bound=bindService(Intent(this,MediaWorkerService::class.java),connection,Context.BIND_AUTO_CREATE)
            if(!bound)finish(false)else handler.postDelayed(timeout,900000)
        }catch(_:Exception){finish(false)}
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
