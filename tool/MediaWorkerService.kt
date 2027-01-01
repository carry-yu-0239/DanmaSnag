package io.danmasnag.danmasnag

import android.app.Service
import android.content.Context
import android.content.Intent
import android.media.MediaCodec
import android.media.MediaExtractor
import android.media.MediaFormat
import android.media.MediaMuxer
import android.os.*
import android.util.Log
import java.util.concurrent.atomic.AtomicInteger
import com.antonkarpenko.ffmpegkit.FFmpegKit
import com.antonkarpenko.ffmpegkit.ReturnCode
import java.io.File
import java.nio.ByteBuffer
import java.util.concurrent.Executors

// Only this private secondary process loads native media engines.
class MediaWorkerService : Service() {
    private val worker = Executors.newSingleThreadExecutor()
    private val active = AtomicInteger(0)
    private val messenger = Messenger(Handler(Looper.getMainLooper()) { msg ->
        val type=msg.what
        val reply = msg.replyTo
        val args = msg.data.getStringArrayList("args")
        val video = msg.data.getString("video")
        val audio = msg.data.getString("audio")
        val output = msg.data.getString("output")
        active.incrementAndGet()
        worker.execute {
            val result = Message.obtain(null, 1)
            val response = Bundle()
            try {
                if (type == 1) {
                    val v=checkedFile(this, video ?: error("缺少视频轨道"))
                    val a=audio?.let { checkedFile(this,it) }
                    val out=checkedFile(this, output ?: error("缺少输出路径"))
                    try {
                        NativeMp4Muxer.merge(v,a,out)
                    } catch (e: Exception) {
                        out.delete()
                        val cmd=mutableListOf("-hide_banner","-loglevel","error","-nostdin","-y","-i",v.path)
                        if(a!=null)cmd.addAll(listOf("-i",a.path))
                        cmd.addAll(listOf("-map","0:v:0"))
                        if(a!=null)cmd.addAll(listOf("-map","1:a:0"))
                        cmd.addAll(listOf("-c","copy","-movflags","+faststart",out.path))
                        runFfmpeg(cmd)
                    }
                    require(out.isFile && out.length()>0) {"输出文件为空"}
                } else if (type == 2) {
                    require(!args.isNullOrEmpty())
                    runFfmpeg(args)
                } else error("非法媒体操作")
                response.putBoolean("ok",true)
            } catch(t:Throwable) {
                response.putBoolean("ok",false)
                // Do not return native logs containing media URLs or local paths.
                response.putString("error","媒体封装失败，原始轨道已保留 ("+t.javaClass.simpleName+")")
            }
            active.decrementAndGet()
            result.data=response
            try { reply?.send(result) } catch(_:RemoteException) {}
        }
        true
    })
    override fun onBind(intent:Intent):IBinder=messenger.binder
    // A native call may ignore interruption. When the last client times out or
    // disappears, terminate only this private media process instead of leaving
    // a stuck engine that would poison subsequent attempts.
    override fun onUnbind(intent:Intent):Boolean {
        if(active.get()>0){
            Log.w("DanmaSnagMedia","Client disconnected during media work; restarting isolated worker")
            android.os.Process.killProcess(android.os.Process.myPid())
        }
        return false
    }
    override fun onDestroy(){worker.shutdownNow();super.onDestroy()}
    private fun runFfmpeg(args:List<String>) {
        require(args.size in 2..80)
        // All inputs and output must be app-private files. No remote protocols.
        for(i in args.indices)if(args[i]=="-i") { require(i+1<args.size);checkedFile(this,args[i+1]) }
        val out=checkedFile(this,args.last())
        // Bound FFmpeg decoder, encoder and filter threading; also avoid stdin
        // interaction in app/background service processes.
        val bounded = mutableListOf("-nostdin", "-filter_threads", "1", "-filter_complex_threads", "1")
        for (i in 0 until args.lastIndex) {
            if (args[i] == "-i") bounded.addAll(listOf("-threads","1"))
            bounded.add(args[i])
        }
        bounded.addAll(listOf("-threads","1",args.last()))
        Log.i("DanmaSnagMedia","FFmpeg start")
        val session=FFmpegKit.executeWithArguments(bounded.toTypedArray())
        Log.i("DanmaSnagMedia","FFmpeg end")
        require(ReturnCode.isSuccess(session.returnCode) && out.isFile && out.length()>0){"封装失败"}
    }
    companion object {
        fun checkedFile(context:Context, path:String):File {
            val f=File(path).canonicalFile
            val allowed=File(context.applicationInfo.dataDir).canonicalFile
            require(f.path.startsWith(allowed.path+File.separator)){"路径无效"}
            return f
        }
    }
}

object NativeMp4Muxer {
    // The Android system muxer handles the common DASH -> MP4 path first.
    fun merge(video:File,audio:File?,out:File){
        val sources=listOf(video)+listOfNotNull(audio)
        val extractors=sources.map{MediaExtractor()}
        var muxer:MediaMuxer?=null
        var started=false
        try {
            sources.forEachIndexed{i,file->extractors[i].setDataSource(file.path)}
            val m=MediaMuxer(out.path,MediaMuxer.OutputFormat.MUXER_OUTPUT_MPEG_4)
            muxer=m
            val ids=extractors.mapIndexed{i,ex->
                val prefix=if(i==0)"video/" else "audio/"
                val index=(0 until ex.trackCount).firstOrNull{ex.getTrackFormat(it).getString(MediaFormat.KEY_MIME)?.startsWith(prefix)==true}?:error("缺少媒体轨道")
                val format=ex.getTrackFormat(index)
                ex.selectTrack(index)
                m.addTrack(format)
            }
            m.start();started=true
            // Cap each sample to prevent unbounded native/direct allocations.
            val buffer=ByteBuffer.allocateDirect(16*1024*1024)
            val info=MediaCodec.BufferInfo()
            val base=extractors.map{it.sampleTime.coerceAtLeast(0)}.minOrNull()?:0L
            val samples=IntArray(extractors.size)
            while(true){
                val idx=extractors.indices.filter{extractors[it].sampleTime>=0}.minByOrNull{extractors[it].sampleTime}?:break
                val ex=extractors[idx];buffer.clear()
                val sampleSize=ex.sampleSize
                require(sampleSize>=0 && sampleSize<=buffer.capacity()){"媒体帧异常"}
                val size=ex.readSampleData(buffer,0)
                require(size>=0 && size.toLong()==sampleSize){"媒体帧不完整"}
                require((ex.sampleFlags and MediaExtractor.SAMPLE_FLAG_ENCRYPTED)==0){"不支持加密媒体"}
                val flags=if((ex.sampleFlags and MediaExtractor.SAMPLE_FLAG_SYNC)!=0)MediaCodec.BUFFER_FLAG_KEY_FRAME else 0
                buffer.position(0);buffer.limit(size)
                info.set(0,size,(ex.sampleTime-base).coerceAtLeast(0),flags)
                m.writeSampleData(ids[idx],buffer,info)
                samples[idx]++
                ex.advance()
            }
            require(samples.all{it>0}){"媒体轨道为空"}
            m.stop();started=false
        }catch(e:Exception){
            if(started)try{muxer?.stop()}catch(_:Exception){}
            out.delete();throw e
        }finally{
            try{muxer?.release()}catch(_:Exception){}
            extractors.forEach{try{it.release()}catch(_:Exception){}}
        }
    }
}
