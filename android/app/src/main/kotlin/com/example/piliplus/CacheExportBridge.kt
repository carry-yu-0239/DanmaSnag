package com.example.piliplus

import android.content.ComponentName
import android.content.Context
import android.content.Intent
import android.content.ServiceConnection
import android.os.*
import io.flutter.plugin.common.MethodChannel

/** Binds to a second process only while a cache export is in progress. */
object CacheExportBridge {
    fun mux(context: Context, args: Bundle, result: MethodChannel.Result) {
        val handler = Handler(Looper.getMainLooper())
        var done = false
        var bound = false
        lateinit var connection: ServiceConnection
        lateinit var timeout: Runnable
        fun finish(ok: Boolean, error: String? = null) {
            if (done) return
            done = true
            handler.removeCallbacks(timeout)
            if (bound) try { context.unbindService(connection) } catch (_: Exception) {}
            if (ok) result.success(null)
            else result.error("CACHE_EXPORT", error ?: "独立封装进程异常退出，原缓存未改变", null)
        }
        timeout = Runnable { finish(false, "媒体封装超时，原缓存未改变") }
        val reply = Messenger(Handler(Looper.getMainLooper()) { msg ->
            finish(msg.data.getBoolean("ok"), msg.data.getString("error"))
            true
        })
        connection = object : ServiceConnection {
            override fun onServiceConnected(name: ComponentName, binder: IBinder) {
                try {
                    val message = Message.obtain(null, 1)
                    message.data = args
                    message.replyTo = reply
                    Messenger(binder).send(message)
                } catch (_: Exception) { finish(false) }
            }
            override fun onServiceDisconnected(name: ComponentName) { finish(false) }
            override fun onBindingDied(name: ComponentName) { finish(false) }
            override fun onNullBinding(name: ComponentName) { finish(false) }
        }
        try {
            bound = context.bindService(
                Intent(context, CacheExportService::class.java), connection, Context.BIND_AUTO_CREATE
            )
            if (!bound) finish(false) else handler.postDelayed(timeout, 900_000)
        } catch (_: Exception) { finish(false) }
    }
}
