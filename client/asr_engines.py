"""转写引擎：统一成 text(int16 音频, wake_hint) -> 文字。客户端用 --asr 选。

  auto       默认。SenseVoice 把关 + Qwen3-ASR 转写（照余音），见 AutoASR。

  qwen3      Qwen3-ASR 0.6B int8（sherpa-onnx），热词「欧米欧米」。默认。
             2026-12-10 对比（data/asr_bench.md）：噪音、安静段几乎都转成空，自带标点，
             含糊的「欧米欧米」靠热词也能认出，比 Whisper small 快 3 倍。
  sensevoice SenseVoice-Small int8：只有 166 MB、极快（0.02 秒处理 1 秒音频），没有热词；
             噪音里偶尔冒一个「嗯」，这里过滤掉。以后放手机上最合适。
  whisper    原来的 faster-whisper small：提示词里带唤醒词才认得出，但会在噪音里幻听出唤醒词，
             所以要配合客户端的「唤醒词复核」。
"""
import gc
import os
import re
import threading
import time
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
            d = M / "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17"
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


import difflib
import json

_T2S = None


def t2s(text):
    """繁体转简体（对照表 models/t2s.json 借自余音，MIT）。"""
    global _T2S
    if _T2S is None:
        f = M / "t2s.json"
        d = json.loads(f.read_text(encoding="utf-8")) if f.exists() else {"from": "", "to": ""}
        _T2S = str.maketrans(d["from"], d["to"])
    return text.translate(_T2S)


def collapse_repeats(text, n=3):
    """压掉复读（模型卡住时会「谢谢谢谢谢谢……」）：两个字以上的片段连着出现 3 次以上只留一次；
    单个字要连着 5 次以上才压成两个（别把正常的「谢谢」「哈哈」吃掉）。"""
    for size in range(12, 1, -1):
        text = re.sub(r"(.{%d})\1{%d,}" % (size, n - 1), r"\1", text)
    return re.sub(r"(.)\1{4,}", r"\1\1", text)


def _count(t):
    return len(re.sub(r"[\s，。、,.!！?？…]", "", t))


class AutoASR:
    """照余音 asr/server.py 的 one()：每句先过 SenseVoice（很快），再决定要不要交给 Qwen3。
      - SenseVoice 什么都没听出来 → 多半不是人话，不让 Qwen3 去编
      - 短于 0.8 秒 → 只用 SenseVoice（Qwen3 在很短的声音上会编词）
      - Qwen3 的字数比 SenseVoice 多一倍以上 → 判定在编，改用 SenseVoice
      - 去复读、繁转简
      - 闲置卸载：Qwen3-ASR 0.6B 默认按需加载，闲置超过 IDLE_S（默认 600 秒）自动从内存释放"""
    needs_wake_recheck = False
    SHORT_S = 0.8
    IDLE_S = float(os.environ.get("TELETINE_ASR_IDLE_S", "600"))

    def __init__(self):
        self.fast = SherpaASR("sensevoice")
        self._acc = None
        self._acc_used = 0.0
        self._lock = threading.Lock()
        self.last = {}
        if self.IDLE_S > 0:
            threading.Thread(target=self._reaper, daemon=True).start()

    def _get_acc(self):
        if self._acc is None:
            t0 = time.time()
            self._acc = SherpaASR("qwen3")
            print(f"[转写] Qwen3-ASR 按需加载完成 ({time.time() - t0:.1f}s)")
        self._acc_used = time.time()
        return self._acc

    def _reaper(self):
        while True:
            time.sleep(30)
            with self._lock:
                if self._acc is not None and (time.time() - self._acc_used) > self.IDLE_S:
                    self._acc = None
                    gc.collect()
                    print("[转写] Qwen3-ASR 闲置超 10 分钟，已自动卸载释放内存")

    def text(self, audio, wake_hint=True):
        dur = len(audio) / R
        f = t2s(self.fast.text(audio))
        if not f:
            self.last = {"engine": "none", "why": "SenseVoice 没听出字"}
            return ""
        if dur < self.SHORT_S:
            self.last = {"engine": "fast", "why": "短句"}
            return f
        with self._lock:
            q = collapse_repeats(t2s(self._get_acc().text(audio)))
        if not q:
            self.last = {"engine": "fast", "why": "Qwen3 为空"}
            return f
        if _count(q) > 2 * _count(f) + 6:
            self.last = {"engine": "fast", "why": "Qwen3 疑似编词"}
            return f
        agree = difflib.SequenceMatcher(None, re.sub(r"\W", "", q), re.sub(r"\W", "", f)).ratio()
        self.last = {"engine": "accurate", "agree": round(agree, 2)}
        return q


def make(kind, whisper_model="small"):
    print(f"[转写] 加载 {kind} ……")
    eng = (WhisperASR(whisper_model) if kind == "whisper" else AutoASR() if kind == "auto" else SherpaASR(kind))
    print("[转写] 就绪")
    return eng
