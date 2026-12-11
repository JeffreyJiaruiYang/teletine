"""转写引擎：统一成 text(int16 音频, wake_hint) -> 文字。客户端用 --asr 选。

  qwen3      Qwen3-ASR 0.6B int8（sherpa-onnx），热词「欧米欧米」。默认。
             2026-12-10 对比（data/asr_bench.md）：噪音、安静段几乎都转成空，自带标点，
             含糊的「欧米欧米」靠热词也能认出，比 Whisper small 快 3 倍。
  sensevoice SenseVoice-Small int8：只有 166 MB、极快（0.02 秒处理 1 秒音频），没有热词；
             噪音里偶尔冒一个「嗯」，这里过滤掉。以后放手机上最合适。
  whisper    原来的 faster-whisper small：提示词里带唤醒词才认得出，但会在噪音里幻听出唤醒词，
             所以要配合客户端的「唤醒词复核」。
"""
import re
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
M = HERE / "models"
R = 16000
WAKE_HOTWORD = "欧米欧米"
# 只有语气词的结果（SenseVoice / Paraformer 在噪音里常吐这些）当作没听到
FILLER = re.compile(r"^[\s嗯啊呃哦唔噢诶欸我好的嗯嗯。，、,.!！?？]*$")


def _find(d, pattern):
    hit = sorted(Path(d).rglob(pattern))
    if not hit:
        raise FileNotFoundError(f"{d} 里找不到 {pattern}，模型没下载？")
    return str(hit[0])


class SherpaASR:
    needs_wake_recheck = False

    def __init__(self, kind, threads=4):
        import sherpa_onnx as so
        self.kind = kind
        if kind == "qwen3":
            d = M / "sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25"
            self.rec = so.OfflineRecognizer.from_qwen3_asr(
                conv_frontend=_find(d, "conv_frontend*.onnx"), encoder=_find(d, "encoder*.onnx"),
                decoder=_find(d, "decoder*.onnx"), tokenizer=str(d / "tokenizer"),
                num_threads=threads)   # 2026-12-11 去掉热词「欧米欧米」：它让噪音被转成唤醒词、也把别的词带偏
        elif kind == "sensevoice":
            d = M / "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2025-09-09"
            self.rec = so.OfflineRecognizer.from_sense_voice(
                model=_find(d, "model.int8.onnx"), tokens=_find(d, "tokens.txt"),
                language="zh", use_itn=True, num_threads=threads)
        else:
            raise ValueError(kind)

    def text(self, audio, wake_hint=True):
        s = self.rec.create_stream()
        s.accept_waveform(R, audio.astype(np.float32) / 32768)
        self.rec.decode_stream(s)
        t = s.result.text.strip()
        return "" if FILLER.match(t) else t


class WhisperASR:
    needs_wake_recheck = True        # 提示词会让它在噪音里编出唤醒词，客户端要复核

    def __init__(self, model_name="small"):
        from faster_whisper import WhisperModel
        self.m = WhisperModel(model_name, device="cpu", compute_type="int8")

    def text(self, audio, wake_hint=True):
        prompt = "以下是普通话的句子。欧米欧米。" if wake_hint else "以下是普通话的句子。"
        segs, _ = self.m.transcribe(audio.astype(np.float32) / 32768, language="zh",
                                    initial_prompt=prompt, vad_filter=False)
        return "".join(s.text for s in segs if s.no_speech_prob < 0.6 and s.avg_logprob > -1.0).strip()


def make(kind, whisper_model="small"):
    print(f"[转写] 加载 {kind} ……")
    eng = WhisperASR(whisper_model) if kind == "whisper" else SherpaASR(kind)
    print("[转写] 就绪")
    return eng
