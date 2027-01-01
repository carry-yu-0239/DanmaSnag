package io.danmasnag.danmasnag

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.media.MediaExtractor
import android.media.MediaFormat
import android.os.*
import android.app.Activity
import android.app.Instrumentation
import java.io.File
import java.security.KeyStore
import java.util.concurrent.CountDownLatch
import java.util.concurrent.TimeUnit

/** Framework-only instrumentation: no AndroidX dependencies stripped by release R8. */
class NativeIntegrationRunner : Instrumentation() {
    override fun onCreate(arguments:Bundle?) {
        super.onCreate(arguments)
        start()
    }
    override fun onStart() {
        val tests=NativeIntegrationTest(this)
        val cases=listOf(
            "encryptedSessionSurvivesFreshStoreAndLogout" to tests::encryptedSessionSurvivesFreshStoreAndLogout,
            "realAndroidMediaWorkerMergesFragmentedTracks" to tests::realAndroidMediaWorkerMergesFragmentedTracks,
            "isolatedNativeFfmpegConvertsRealFlv" to tests::isolatedNativeFfmpegConvertsRealFlv
        )
        val report=StringBuilder()
        var failures=0
        for ((name, run) in cases) {
            try { run(); report.append("PASS ").append(name).append('\n') }
            catch (e:Throwable) {
                failures++
                report.append("FAIL ").append(name).append('\n').append(android.util.Log.getStackTraceString(e)).append('\n')
            }
        }
        if(failures==0) report.append("OK (3 tests)\n")
        else report.append("FAILED: ").append(failures).append(" of 3 tests\n")
        finish(if(failures==0) Activity.RESULT_OK else Activity.RESULT_CANCELED, Bundle().apply{putString("stream",report.toString())})
    }
}

class NativeIntegrationTest(private val instrumentation:Instrumentation) {
    private fun assertTrue(value:Boolean) { assertTrue("expected true",value) }
    private fun assertTrue(message:String?, value:Boolean) { if(!value) throw AssertionError(message ?: "expected true") }
    private fun assertFalse(value:Boolean) { if(value) throw AssertionError("expected false") }
    private fun assertEquals(expected:Any?,actual:Any?) {
        if(expected!=actual) throw AssertionError("expected <$expected>, actual <$actual>")
    }
    private val context:Context=instrumentation.targetContext
    fun encryptedSessionSurvivesFreshStoreAndLogout(){
        val alias="DanmaSnag.Session.test"
        val name="danmasnag-session-test"
        val value="""{"cookies":{"SESSDATA":"synthetic-fixture"},"profile":{"uid":42}}"""
        try {
            SecureSessionStore(context,alias,name).write(value)
            val fresh=SecureSessionStore(context,alias,name)
            assertEquals(value,fresh.read()["data"])
            assertFalse(File(context.noBackupFilesDir,name).readBytes().toString(Charsets.ISO_8859_1).contains("synthetic-fixture"))
            fresh.delete()
            assertEquals("empty",SecureSessionStore(context,alias,name).read()["state"])
        } finally {
            File(context.noBackupFilesDir,name).delete()
            KeyStore.getInstance("AndroidKeyStore").apply{load(null);if(containsAlias(alias))deleteEntry(alias)}
        }
    }
    private fun media(what:Int, args:Bundle):Bundle{
        val latch=CountDownLatch(1)
        var response:Bundle?=null
        val reply=Messenger(Handler(Looper.getMainLooper()){msg->response=msg.data;latch.countDown();true})
        val conn=object:ServiceConnection{
            override fun onServiceConnected(name:ComponentName,binder:IBinder){
                try{val m=Message.obtain(null,what);m.data=args;m.replyTo=reply;Messenger(binder).send(m)}
                catch(e:Exception){response=Bundle().apply{putBoolean("ok",false);putString("error","binder")};latch.countDown()}
            }
            override fun onServiceDisconnected(name:ComponentName){response=Bundle().apply{putBoolean("ok",false);putString("error","worker disconnected")};latch.countDown()}
            override fun onBindingDied(name:ComponentName){onServiceDisconnected(name)}
        }
        val bound=context.bindService(Intent(context,MediaWorkerService::class.java),conn,Context.BIND_AUTO_CREATE)
        assertTrue(bound)
        try{assertTrue("media worker timed out",latch.await(90,TimeUnit.SECONDS));return response?:error("no reply")}
        finally{context.unbindService(conn)}
    }
    private fun fixture(dir:File,name:String):File{
        val f=File(dir,name)
        instrumentation.context.assets.open(name).use{src->f.outputStream().use{src.copyTo(it)}}
        return f
    }
    private fun trackTypes(file:File):Set<String>{
        val ex=MediaExtractor()
        try{ex.setDataSource(file.path);return (0 until ex.trackCount).mapNotNull{i->ex.getTrackFormat(i).getString(MediaFormat.KEY_MIME)?.substringBefore('/')}.toSet()}
        finally{ex.release()}
    }
    fun realAndroidMediaWorkerMergesFragmentedTracks(){
        val dir=File(context.filesDir,"native-test-mux").apply{mkdirs()}
        try{
            val video=fixture(dir,"fixture-video.mp4")
            val audio=fixture(dir,"fixture-audio.m4a")
            val out=File(dir,"combined.mp4")
            val response=media(1,Bundle().apply{putString("video",video.path);putString("audio",audio.path);putString("output",out.path)})
            assertTrue(response.getString("error"),response.getBoolean("ok"))
            assertTrue(out.isFile&&out.length()>0)
            assertEquals(setOf("video","audio"),trackTypes(out))
        }finally{dir.deleteRecursively()}
    }
    fun isolatedNativeFfmpegConvertsRealFlv(){
        val dir=File(context.filesDir,"native-test-flv").apply{mkdirs()}
        try{
            val flv=fixture(dir,"fixture.flv")
            val out=File(dir,"converted.mp4")
            val args=arrayListOf("-hide_banner","-loglevel","error","-y","-i",flv.path,"-map","0:v:0","-c:v","mpeg4","-q:v","3",out.path)
            val result=media(2,Bundle().apply{putStringArrayList("args",args)})
            assertTrue(result.getString("error"),result.getBoolean("ok"))
            assertEquals(setOf("video"),trackTypes(out))
        }finally{dir.deleteRecursively()}
    }
}
