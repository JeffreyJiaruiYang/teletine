"""转写模型对比：Whisper small（现在用的）vs SenseVoice vs Paraformer vs Qwen3-ASR

用法：.venv\\Scripts\\python asr_bench.py            结果打印出来，同时写到 data\\asr_bench.md
测试内容：
  1. 你的录音：用客户端同样的「按停顿切句」切成一句一句，每句四个模型各转一遍
  2. 唤醒词：只含「欧米欧米」的那一小段
  3. 幻听：白噪音、粉噪音、安静段，看会不会编出句子
  4. 速度：处理 1 秒音频要多少秒（越小越快）
"""
import glob
import os
import queue
import sys
import time
from pathlib import Path

import numpy as np

sys.stdout.reconfigure(encoding="utf-8")
HERE = Path(__file__).resolve().parent
M = HERE / "models"
R = 16000
os.environ.setdefault("HF_HOME", str(HERE / ".cache" / "huggingface"))
os.environ.setdefault("HF_HUB_OFFLINE", "1")


def load_wav(f):
    raw = open(f, "rb").read()[44:]
    return np.frombuffer(raw[:len(raw) // 2 * 2], np.int16)


# ---------------- 四个模型，统一成 transcribe(int16 音频) -> 文字 ----------------
def make_whisper(prompt):
    from faster_whisper import WhisperModel
    m = WhisperModel("small", device="cpu", compute_type="int8")

    def run(a):
        segs, _ = m.transcribe(a.astype(np.float32) / 32768, language="zh", initial_prompt=prompt, vad_filter=False)
        return "".join(s.text for s in segs if s.no_speech_prob < 0.6 and s.avg_logprob > -1.0).strip()
    return run


def make_sherpa(rec):
    def run(a):
        s = rec.create_stream()
        s.accept_waveform(R, a.astype(np.float32) / 32768)
        rec.decode_stream(s)
        return s.result.text.strip()
    return run


def find(d, *names):
    for n in names:
        hit = sorted(Path(d).rglob(n))
        if hit:
            return str(hit[0])
    raise FileNotFoundError(f"{d}: {names}")


def models():
    import sherpa_onnx as so
    out = {"Whisper small（带唤醒词提示）": make_whisper("以下是普通话的句子。欧米欧米。"),
           "Whisper small（不带提示）": make_whisper("以下是普通话的句子。")}
    d = M / "sherpa-onnx-sense-voice-zh-en-ja-ko-yue-int8-2024-07-17"
    if d.exists():
        out["SenseVoice"] = make_sherpa(so.OfflineRecognizer.from_sense_voice(
            model=find(d, "model.int8.onnx", "*.onnx"), tokens=find(d, "tokens.txt"),
            language="zh", use_itn=True, num_threads=4))
    d = M / "sherpa-onnx-paraformer-zh-int8-2025-10-07"
    if d.exists():
        out["Paraformer"] = make_sherpa(so.OfflineRecognizer.from_paraformer(
            paraformer=find(d, "model.int8.onnx", "*.onnx"), tokens=find(d, "tokens.txt"), num_threads=4))
    d = M / "sherpa-onnx-qwen3-asr-0.6B-int8-2026-03-25"
    if d.exists():
        kw = dict(conv_frontend=find(d, "conv_frontend*.onnx", "*frontend*.onnx"),
                  encoder=find(d, "encoder*.onnx"), decoder=find(d, "decoder*.onnx"),
                  tokenizer=str(Path(find(d, "tokenizer.json", "vocab.json")).parent), num_threads=4)
        out["Qwen3-ASR"] = make_sherpa(so.OfflineRecognizer.from_qwen3_asr(**kw))
        out["Qwen3-ASR（热词：欧米欧米）"] = make_sherpa(so.OfflineRecognizer.from_qwen3_asr(**kw, hotwords="欧米欧米"))
    return out


# ---------------- 测试素材 ----------------
def utterances(pcm):
    """和客户端一样按停顿切句（直接复用 client.Transcriber.utterances）。"""
    from client import Transcriber
    t = Transcriber.__new__(Transcriber)
    t.q, t.pause_frames, t.max_frames, t.floor = queue.Queue(), 10, 250, 0.01
    t.audio_t, t.ptt_down = 0.0, False
    for i in range(0, len(pcm), 1600):
        t.q.put(pcm[i:i + 1600])
    t.q.put(np.zeros(R * 3, np.int16))
    t.q.put(None)                                   # 结束标记：frames() 拿到 None 就停

    def frames():
        buf = np.zeros(0, np.int16)
        while True:
            x = t.q.get()
            if x is None:
                return
            buf = np.concatenate([buf, x])
            while len(buf) >= 1600:
                yield buf[:1600]
                buf = buf[1600:]
    t.frames = frames
    return [u for u in t.utterances() if isinstance(u, np.ndarray)]


def main():
    from organizer import after_wake
    ms = models()
    print("模型：", "、".join(ms), "\n")
    rec = sorted(glob.glob(str(HERE / "recordings" / "*.wav")))
    clips = []
    for f in rec:
        for u in utterances(load_wav(f)):
            if len(u) > R * 0.6:
                clips.append((Path(f).stem[-6:], u))
    a = load_wav(rec[0])
    rng = np.random.default_rng(1)
    pink = np.cumsum(rng.normal(0, 300, R * 3)); pink -= np.convolve(pink, np.ones(400) / 400, "same")
    special = [("唤醒词：只有「欧米欧米」", a[int(53.4 * R):int(56.0 * R)]),
               ("唤醒词 + 后面的话", a[int(53.4 * R):int(60.0 * R)]),
               ("噪音：白噪音", np.clip(rng.normal(0, 1500, R * 3), -32000, 32000).astype(np.int16)),
               ("噪音：粉噪音", np.clip(pink, -32000, 32000).astype(np.int16)),
               ("噪音：录音开头的安静段", a[5 * R:9 * R])]

    lines = ["# 转写模型对比", "", f"录音切成 {len(clips)} 句；另有唤醒词和噪音专项。", ""]
    speed = {k: [0.0, 0.0] for k in ms}

    def row(title, audio):
        print(f"── {title}（{len(audio) / R:.1f} 秒）")
        lines.append(f"### {title}（{len(audio) / R:.1f} 秒）")
        for k, fn in ms.items():
            t0 = time.perf_counter(); text = fn(audio); dt = time.perf_counter() - t0
            speed[k][0] += dt; speed[k][1] += len(audio) / R
            wake = after_wake(text) is not None
            mark = " ★唤醒" if wake else ""
            print(f"   {k:24s} {text or '（空）'}{mark}")
            lines.append(f"- **{k}**：{text or '（空）'}{mark}")
        lines.append("")

    for title, audio in special:
        row(title, audio)
    for i, (src, audio) in enumerate(clips, 1):
        row(f"录音 {src} 第 {i} 句", audio)

    print("\n速度（处理 1 秒音频用多少秒，越小越快）：")
    lines += ["## 速度（处理 1 秒音频用多少秒，越小越快）", ""]
    for k, (t, s) in speed.items():
        print(f"   {k:24s} {t / max(s, 1e-9):.3f}")
        lines.append(f"- {k}：{t / max(s, 1e-9):.3f}")
    out = HERE / "data" / "asr_bench.md"
    out.write_text("\n".join(lines), encoding="utf-8")
    print(f"\n已写入 {out}")


if __name__ == "__main__":
    main()
