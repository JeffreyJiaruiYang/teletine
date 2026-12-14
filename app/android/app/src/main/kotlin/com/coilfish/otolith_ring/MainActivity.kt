package com.coilfish.otolith_ring

import android.content.Intent
import android.os.Bundle
import android.util.Log
import com.google.mlkit.genai.common.DownloadStatus
import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.prompt.Generation
import com.google.mlkit.genai.prompt.TextPart
import com.google.mlkit.genai.prompt.generateContentRequest
import io.flutter.embedding.android.FlutterActivity
import io.flutter.embedding.engine.FlutterEngine
import io.flutter.plugin.common.MethodChannel
import kotlinx.coroutines.CoroutineScope
import kotlinx.coroutines.Dispatchers
import kotlinx.coroutines.SupervisorJob
import kotlinx.coroutines.launch
import kotlinx.coroutines.withTimeout

/**
 * 端侧大模型（安卓 AI Core / Gemini Nano，ML Kit GenAI Prompt API）。实验选项：
 * 设置里 API 地址填 "aicore" 时，整理服务通过 teletine/aicore 通道调这里。
 * 调试探针：adb shell am start -n com.coilfish.otolith_ring/.MainActivity --es aicore_probe "提示词"
 * 结果打在 logcat 的 TeletineAICore 标签下。
 */
class MainActivity : FlutterActivity() {
    private val scope = CoroutineScope(SupervisorJob() + Dispatchers.Main)
    private val model by lazy { Generation.getClient() }

    private fun statusName(s: Int) = when (s) {
        FeatureStatus.AVAILABLE -> "available"
        FeatureStatus.DOWNLOADABLE -> "downloadable"
        FeatureStatus.DOWNLOADING -> "downloading"
        else -> "unavailable"
    }

    private suspend fun generate(prompt: String, temperature: Float): String {
        val r = model.generateContent(generateContentRequest(TextPart(prompt)) {
            this.temperature = temperature
            topK = 10
        })
        return r.candidates.firstOrNull()?.text ?: ""
    }

    private suspend fun ensureModel(log: (String) -> Unit): String {
        log("checkStatus…")
        var s = statusName(withTimeout(20_000) { model.checkStatus() })
        log("checkStatus = $s")
        if (s == "downloadable") {
            model.download().collect { d ->
                when (d) {
                    is DownloadStatus.DownloadStarted -> log("下载开始")
                    is DownloadStatus.DownloadProgress -> log("已下载 ${d.totalBytesDownloaded / 1048576} MB")
                    DownloadStatus.DownloadCompleted -> log("下载完成")
                    is DownloadStatus.DownloadFailed -> log("下载失败：${d.e.message}")
                }
            }
            s = statusName(model.checkStatus())
        }
        return s
    }

    override fun configureFlutterEngine(flutterEngine: FlutterEngine) {
        super.configureFlutterEngine(flutterEngine)
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "teletine/audio_lab").setMethodCallHandler { call, result ->
            val flag = android.view.WindowManager.LayoutParams.FLAG_KEEP_SCREEN_ON
            when (call.method) {
                "awake" -> {
                    if (call.arguments == true) window.addFlags(flag) else window.clearFlags(flag)
                    result.success(null)
                }
                else -> result.notImplemented()
            }
        }
        MethodChannel(flutterEngine.dartExecutor.binaryMessenger, "teletine/aicore").setMethodCallHandler { call, result ->
            scope.launch {
                try {
                    when (call.method) {
                        "status" -> result.success(statusName(model.checkStatus()))
                        "ensure" -> result.success(ensureModel { Log.i(TAG, it) })
                        "generate" -> result.success(generate(call.argument<String>("prompt") ?: "",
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
        probe(intent)
    }

    override fun onNewIntent(intent: Intent) {
        super.onNewIntent(intent)
        probe(intent)
    }

    private fun probe(intent: Intent?) {
        if (intent?.getBooleanExtra("aicore_batch", false) == true) {
            // 批量：读 外部文件目录/probe.txt，提示词之间用一行 ===== 分开（adb push 进去）
            val f = java.io.File(getExternalFilesDir(null), "probe.txt")
            scope.launch {
                ensureModel { Log.i(TAG, it) }
                f.readText().split("\n=====\n").map { it.trim() }.filter { it.isNotEmpty() }.forEachIndexed { i, p ->
                    val t0 = System.currentTimeMillis()
                    val out = try { generate(p, 0.2f) } catch (e: Throwable) { "出错：$e" }
                    Log.i(TAG, "#$i 耗时 ${System.currentTimeMillis() - t0} ms，输出：${out.replace("\n", " ")}")
                }
                Log.i(TAG, "批量结束")
            }
            return
        }
        val p = intent?.getStringExtra("aicore_probe") ?: return
        scope.launch {
            try {
                val s = ensureModel { Log.i(TAG, it) }
                Log.i(TAG, "状态：$s")
                if (s != "available") return@launch
                val t0 = System.currentTimeMillis()
                val out = generate(p, 0.2f)
                Log.i(TAG, "耗时 ${System.currentTimeMillis() - t0} ms，输出：${out.replace("\n", " ")}")
            } catch (e: Throwable) {
                Log.e(TAG, "出错：$e", e)
            }
        }
    }

    companion object { const val TAG = "TeletineAICore" }
}
