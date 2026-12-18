package com.coilfish.otolith_ring

import com.google.mlkit.genai.common.DownloadStatus
import com.google.mlkit.genai.common.FeatureStatus
import com.google.mlkit.genai.prompt.Generation
import com.google.mlkit.genai.prompt.TextPart
import com.google.mlkit.genai.prompt.generateContentRequest
import kotlinx.coroutines.withTimeout

/**
 * 端侧大模型（安卓 AI Core / Gemini Nano，ML Kit GenAI Prompt API）。
 * App 里通过 teletine/aicore 通道调用；开发者模式下也可以用 adb 探测（见 DevReceiver）。
 */
object AiCore {
    const val TAG = "TeletineAICore"

    val model by lazy { Generation.getClient() }

    fun statusName(s: Int) = when (s) {
        FeatureStatus.AVAILABLE -> "available"
        FeatureStatus.DOWNLOADABLE -> "downloadable"
        FeatureStatus.DOWNLOADING -> "downloading"
        else -> "unavailable"
    }

    suspend fun status(): String = statusName(model.checkStatus())

    suspend fun generate(prompt: String, temperature: Float): String {
        val r = model.generateContent(generateContentRequest(TextPart(prompt)) {
            this.temperature = temperature
            topK = 10
        })
        return r.candidates.firstOrNull()?.text ?: ""
    }

    suspend fun ensureModel(log: (String) -> Unit): String {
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
}
