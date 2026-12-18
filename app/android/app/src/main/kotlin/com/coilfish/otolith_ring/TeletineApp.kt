package com.coilfish.otolith_ring

import android.app.Application
import android.content.Context
import android.util.Log
import io.reactivex.exceptions.UndeliverableException
import io.reactivex.plugins.RxJavaPlugins
import java.io.File
import java.io.IOException
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 进程级的初始化，比任何 Activity、前台服务、Flutter 插件都早。
 *
 * 1. RxJava 全局错误处理。蓝牙插件 flutter_reactive_ble 底下是 RxAndroidBle：饼干短暂掉线
 *    （status 8 连接超时）时，插件在取消订阅后还会抛一个 BleDisconnectedException，这时已经没有
 *    订阅者接收，RxJava 默认会把它当未捕获异常，整个 app 直接崩溃（12-14 到 12-17 一共崩了 14 次，
 *    每次要几分钟到十几分钟才恢复）。按 RxJava 官方建议：没人接收的异常、IO 异常只记日志；
 *    真正的程序错误照样崩溃，免得把 bug 藏起来。
 * 2. 开发者模式打开时，把原生层的崩溃写进持久日志（DevLog），重启后也能查到。
 */
class TeletineApp : Application() {
    override fun onCreate() {
        super.onCreate()
        DevLog.init(this)

        RxJavaPlugins.setErrorHandler { e ->
            val cause = if (e is UndeliverableException) e.cause ?: e else e
            if (e is UndeliverableException || cause is IOException || cause is InterruptedException) {
                Log.w(TAG, "忽略没人接收的 RxJava 异常：${cause.javaClass.simpleName}: ${cause.message}")
                DevLog.write("RxJava 吞掉 ${cause.javaClass.simpleName}: ${cause.message}")
                return@setErrorHandler
            }
            val t = Thread.currentThread()
            t.uncaughtExceptionHandler?.uncaughtException(t, e)
        }

        val previous = Thread.getDefaultUncaughtExceptionHandler()
        Thread.setDefaultUncaughtExceptionHandler { t, e ->
            DevLog.write("原生崩溃 线程=${t.name}\n${Log.getStackTraceString(e).take(6000)}")
            previous?.uncaughtException(t, e)
        }
    }

    companion object {
        const val TAG = "TeletineApp"
    }
}

/**
 * 开发者模式的持久日志：app 私有目录 files/dev_logs/ 下，只有开发者模式打开时才写。
 * Dart 那边（dev_mode.dart）写 app.log，这里写 native.log；用 DevReceiver 的 EXPORT_LOGS 导出。
 * 只记连接、电量、模型、崩溃这类运行状态，不记转写内容。
 */
object DevLog {
    private var app: Context? = null
    private val fmt = SimpleDateFormat("MM-dd HH:mm:ss.SSS", Locale.US)
    private const val MAX_BYTES = 1_000_000L

    fun init(context: Context) {
        app = context.applicationContext
    }

    fun dir(context: Context) = File(context.filesDir, "dev_logs")

    @Synchronized
    fun write(message: String) {
        val c = app ?: return
        try {
            if (!DevReceiver.isDevMode(c)) return
            val d = dir(c).apply { mkdirs() }
            val f = File(d, "native.log")
            if (f.length() > MAX_BYTES) f.renameTo(File(d, "native.log.1"))
            f.appendText("${fmt.format(Date())} $message\n")
        } catch (_: Throwable) {
        }
    }
}
