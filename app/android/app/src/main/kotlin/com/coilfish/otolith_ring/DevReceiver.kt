package com.coilfish.otolith_ring

import android.app.ActivityManager
import android.app.ApplicationExitInfo
import android.content.BroadcastReceiver
import android.content.Context
import android.content.Intent
import android.os.Build
import android.util.Log
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import java.io.File
import java.text.SimpleDateFormat
import java.util.Date
import java.util.Locale

/**
 * 开发者模式的调试入口，只给我们自己用。
 *
 * 两道门：
 * 1. Manifest 里要求 android.permission.DUMP —— 只有 adb shell 有这个权限，手机上的其他 app 发不进来；
 * 2. 用户在「关于 Teletine」里点 5 下标志、确认风险后打开开发者模式，没打开就什么都不做。
 *
 * 用法（都要带 -n 指定组件）：
 *   adb shell am broadcast -n com.coilfish.otolith_ring/.DevReceiver -a com.coilfish.otolith_ring.dev.EXPORT_DB
 *   adb pull /sdcard/Android/data/com.coilfish.otolith_ring/files/debug_export/
 *   adb shell am broadcast -n com.coilfish.otolith_ring/.DevReceiver -a com.coilfish.otolith_ring.dev.EXPORT_LOGS
 *   adb shell am broadcast -n com.coilfish.otolith_ring/.DevReceiver -a com.coilfish.otolith_ring.dev.CLEAR_EXPORT
 *   adb shell am broadcast -n com.coilfish.otolith_ring/.DevReceiver -a com.coilfish.otolith_ring.dev.AICORE_PROBE --es prompt "提示词"
 *   adb shell am broadcast -n com.coilfish.otolith_ring/.DevReceiver -a com.coilfish.otolith_ring.dev.AICORE_BATCH
 * EXPORT_LOGS 导出开发者模式期间的持久日志（app.log / native.log）和系统记的 app 退出记录（exit_info.txt，
 * 能看出每次是崩溃、被系统杀、清后台还是升级）。
 * 结果看 logcat 的 TeletineDev / TeletineAICore 标签。导出的文件 1 小时后下次启动 app 时自动删掉。
 */
class DevReceiver : BroadcastReceiver() {
    override fun onReceive(context: Context, intent: Intent) {
        if (!isDevMode(context)) {
            Log.w(TAG, "开发者模式没开，忽略 ${intent.action}")
            return
        }
        when (intent.action) {
            ACTION_EXPORT -> exportDb(context)
            ACTION_LOGS -> exportLogs(context)
            ACTION_CLEAR -> clearExport(context).also { Log.i(TAG, "已删除导出的文件") }
            ACTION_PROBE -> intent.getStringExtra("prompt")?.let { probe(listOf(it)) }
            ACTION_BATCH -> {
                // 提示词放在 外部文件目录/probe.txt，之间用一行 ===== 分开（adb push 进去）
                val f = File(context.getExternalFilesDir(null), "probe.txt")
                if (!f.exists()) {
                    Log.w(TAG, "没有 ${f.path}")
                    return
                }
                probe(f.readText().split("\n=====\n").map { it.trim() }.filter { it.isNotEmpty() })
            }
            else -> Log.w(TAG, "不认识的指令 ${intent.action}")
        }
    }

    private fun exportDb(context: Context) {
        try {
            val out = exportDir(context).apply { mkdirs() }
            val db = context.getDatabasePath("otolith_ring.sqlite3")
            for (suffix in listOf("", "-wal", "-shm", "-journal")) {
                val f = File(db.path + suffix)
                if (f.exists()) f.copyTo(File(out, f.name), overwrite = true)
            }
            Log.i(TAG, "导出完成 -> ${out.path}（用完请 CLEAR_EXPORT，或 1 小时后自动删除）")
        } catch (e: Throwable) {
            Log.e(TAG, "导出失败: $e", e)
        }
    }

    private fun exportLogs(context: Context) {
        try {
            val out = File(exportDir(context), "logs").apply { mkdirs() }
            DevLog.dir(context).listFiles()?.forEach { it.copyTo(File(out, it.name), overwrite = true) }
            File(out, "exit_info.txt").writeText(exitInfo(context))
            Log.i(TAG, "日志导出完成 -> ${out.path}（用完请 CLEAR_EXPORT，或 1 小时后自动删除）")
        } catch (e: Throwable) {
            Log.e(TAG, "日志导出失败: $e", e)
        }
    }

    /** 系统记的最近 50 次 app 退出（Android 11+）：时间、原因、当时内存 */
    private fun exitInfo(context: Context): String {
        if (Build.VERSION.SDK_INT < Build.VERSION_CODES.R) return "Android 11 以下没有退出记录\n"
        val am = context.getSystemService(ActivityManager::class.java)
        val fmt = SimpleDateFormat("yyyy-MM-dd HH:mm:ss", Locale.US)
        return am.getHistoricalProcessExitReasons(context.packageName, 0, 50).joinToString("") {
            "${fmt.format(Date(it.timestamp))}  ${reasonName(it.reason)}  " +
                "importance=${it.importance}  pss=${it.pss / 1024}MB  ${it.description ?: ""}\n"
        }
    }

    private fun reasonName(r: Int) = when (r) {
        ApplicationExitInfo.REASON_CRASH -> "崩溃(Java)"
        ApplicationExitInfo.REASON_CRASH_NATIVE -> "崩溃(原生)"
        ApplicationExitInfo.REASON_ANR -> "无响应(ANR)"
        ApplicationExitInfo.REASON_LOW_MEMORY -> "内存不足被杀"
        ApplicationExitInfo.REASON_USER_REQUESTED -> "用户停止/清后台"
        ApplicationExitInfo.REASON_USER_STOPPED -> "用户强行停止"
        ApplicationExitInfo.REASON_PACKAGE_UPDATED -> "升级安装"
        ApplicationExitInfo.REASON_EXCESSIVE_RESOURCE_USAGE -> "耗电过多被杀"
        ApplicationExitInfo.REASON_SIGNALED -> "被系统信号杀"
        ApplicationExitInfo.REASON_EXIT_SELF -> "自己退出"
        ApplicationExitInfo.REASON_OTHER -> "其他"
        else -> "原因$r"
    }

    private fun probe(prompts: List<String>) {
        scope.launch {
            try {
                val s = AiCore.ensureModel { Log.i(AiCore.TAG, it) }
                Log.i(AiCore.TAG, "状态：$s")
                if (s != "available") return@launch
                prompts.forEachIndexed { i, p ->
                    val t0 = System.currentTimeMillis()
                    val out = try { AiCore.generate(p, 0.2f) } catch (e: Throwable) { "出错：$e" }
                    Log.i(AiCore.TAG, "#$i 耗时 ${System.currentTimeMillis() - t0} ms，输出：${out.replace("\n", " ")}")
                }
            } catch (e: Throwable) {
                Log.e(AiCore.TAG, "出错：$e", e)
            }
        }
    }

    companion object {
        const val TAG = "TeletineDev"
        private const val PREFIX = "com.coilfish.otolith_ring.dev."
        const val ACTION_EXPORT = PREFIX + "EXPORT_DB"
        const val ACTION_CLEAR = PREFIX + "CLEAR_EXPORT"
        const val ACTION_LOGS = PREFIX + "EXPORT_LOGS"
        const val ACTION_PROBE = PREFIX + "AICORE_PROBE"
        const val ACTION_BATCH = PREFIX + "AICORE_BATCH"

        private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

        /** Flutter 的 shared_preferences 存在这个文件里，键名带 flutter. 前缀 */
        fun isDevMode(context: Context) =
            context.getSharedPreferences("FlutterSharedPreferences", Context.MODE_PRIVATE)
                .getBoolean("flutter.dev_mode", false)

        fun exportDir(context: Context) = File(context.getExternalFilesDir(null), "debug_export")

        fun clearExport(context: Context) {
            exportDir(context).deleteRecursively()
        }

        /** 导出超过 1 小时、或开发者模式已关，就删掉，免得数据库副本一直躺在外部目录 */
        fun cleanupStale(context: Context) {
            val dir = exportDir(context)
            if (!dir.exists()) return
            val newest = dir.listFiles()?.maxOfOrNull { it.lastModified() } ?: 0L
            if (!isDevMode(context) || System.currentTimeMillis() - newest > 3_600_000L) {
                dir.deleteRecursively()
                Log.i(TAG, "清理了过期的导出文件")
            }
        }
    }
}
