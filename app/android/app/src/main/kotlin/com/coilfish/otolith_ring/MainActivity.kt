package com.coilfish.otolith_ring

import android.os.Bundle
import android.util.Log
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch

/**
 * 端侧大模型（AI Core）实验选项：设置里 API 地址填 "aicore" 时，整理服务通过 teletine/aicore 通道调这里。
 * 调试入口（导出数据库、AI Core 探测）不在这里：在 DevReceiver，只认 adb，且要先打开开发者模式。
 */
class MainActivity : FlutterActivity() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        val messenger = flutterEngine.dartExecutor.binaryMessenger
        MethodChannel(messenger, "teletine/audio_lab").setMethodCallHandler { call, result ->
            val flag = android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
            when (call.method) {
                "awake" -> {
                    if (call.arguments == true) window.addFlags(flag) else window.clearFlags(flag)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "teletine/dev").setMethodCallHandler { call, result ->
            when (call.method) {
                // 关掉开发者模式时，顺手删掉还没清理的导出文件
                "clearExport" -> {
                    DevReceiver.clearExport(this)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(messenger, "teletine/aicore").setMethodCallHandler { call, result ->
            scope.launch {
                try {
                    when (call.method) {
                        "status" -> result.success(AiCore.status())
                        "ensure" -> result.success(AiCore.ensureModel { Log.i(AiCore.TAG, it) })
                        "generate" -> result.success(AiCore.generate(call.argument<String>("prompt") ?: "",
                            (call.argument<Double>("temperature") ?: 0.2).toFloat()))
                        else -> result.notImplemented()
                    }
                } catch (e: Throwable) {
                    result.error("aicore", e.message ?: e.toString(), null)
                }
            }
        }
    }

    override fun onCreate(savedInstanceState: Bundle?) {
        super.onCreate(savedInstanceState)
        DevReceiver.cleanupStale(this)
    }
}
