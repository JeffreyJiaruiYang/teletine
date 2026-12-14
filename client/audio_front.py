"""前端声音处理：高通滤波 → 分段 AGC → Silero VAD 切句 → 声音分类（挡掉音乐 / 杂音）

照余音（D:\\reference\\yuyin，MIT）的做法：
  - AGC：每一小段把最响处拉到满幅的一半，最多放大 20 倍，前后平滑过渡（server/yuyin_server.py）
  - Silero VAD：门槛 0.35，停顿 0.6 秒算一句结束，最短 0.25 秒，最长 20 秒
  - 转写前用 AudioSet 声音分类判断「是不是人在说话」（asr/server.py：真对话 speech ≥0.95，歌 music ≥0.8，杂音都接近 0）
我们自己加的：100 Hz 高通（去掉衣服蹭麦克风那种低频的咚咚声；推牌的咔哒是高频，靠 VAD 和声音分类挡）。
Silero VAD 用 Teletoast（Remy）里写好的纯 NumPy 版本，安卓上也能跑；
Silero VAD 是 MIT，那份 NumPy 移植的流式门控来自 Omi（MIT），见 D:\\project remy\\hub\\audio.py。
"""
import math
from collections import deque
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
M = HERE / "models"
R = 16000


# ---------------- 100 Hz 高通（二阶 Butterworth，带状态，逐段处理） ----------------
class HighPass:
    def __init__(self, fc=100.0, fs=R):
        w = 2 * math.pi * fc / fs
        cosw, alpha = math.cos(w), math.sin(w) / math.sqrt(2)
        a0 = 1 + alpha
        self.b = np.array([(1 + cosw) / 2, -(1 + cosw), (1 + cosw) / 2]) / a0
        self.a = np.array([1, -2 * cosw, 1 - alpha]) / a0
        self.z = [0.0, 0.0]

    def __call__(self, x):
        b0, b1, b2 = self.b
        _, a1, a2 = self.a
        z1, z2 = self.z
        y = np.empty_like(x)
        for i, v in enumerate(x):               # 直接 II 型转置；1600 个样本一帧，Python 循环足够快
            out = b0 * v + z1
            z1 = b1 * v - a1 * out + z2
            z2 = b2 * v - a2 * out
            y[i] = out
        self.z = [z1, z2]
        return y


# ---------------- 分段 AGC（照余音：最响处到 0.5，最多 ×20，平滑过渡） ----------------
class AGC:
    TARGET, MAX_GAIN = 0.5, 20.0

    def __init__(self):
        self.gain = 1.0

    def __call__(self, x):
        peak = float(np.abs(x).max()) if len(x) else 0.0
        g = min(self.MAX_GAIN, max(1.0, self.TARGET / max(peak, 1e-6)))
        ramp = np.linspace(self.gain, g, len(x), dtype=np.float32)
        self.gain = g
        return np.clip(x * ramp, -1.0, 1.0)


# ---------------- Silero VAD v5，纯 NumPy（搬自 Remy hub/audio.py 的 NumpySilero） ----------------
def _conv1d(x, weight, bias, stride=1, pad=0):
    if pad:
        x = np.pad(x, ((0, 0), (pad, pad)))
    kernel = weight.shape[2]
    steps = (x.shape[1] - kernel) // stride + 1
    out = np.zeros((weight.shape[0], steps), dtype=np.float32)
    for k in range(kernel):
        out += weight[:, :, k] @ x[:, k:k + stride * (steps - 1) + 1:stride]
    return out if bias is None else out + bias[:, None]


def _sigmoid(x):
    return 0.5 * (1.0 + np.tanh(0.5 * x))


class NumpySilero:
    PAD = 64

    def __init__(self, path=M / "silero_vad.npz"):
        with np.load(path) as data:
            self._w = {k: data[k].astype(np.float32) for k in data.files}
        self._basis = self._w["stft_basis"][:, 0, :]
        self._out_w = self._w["out_w"][:, :, 0]
        self.reset()

    def reset(self):
        self.state = np.zeros((2, 1, 128), np.float32)
        self.ctx = np.zeros(self.PAD, np.float32)

    def prob(self, win512):
        """一个 512 样本（32 ms）的窗 → 说话概率；内部带着上一窗的 64 样本上下文和 LSTM 状态。"""
        w = self._w
        x = np.concatenate([self.ctx, win512.astype(np.float32)])
        self.ctx = x[-self.PAD:]
        audio = np.pad(x, (0, self.PAD), mode="reflect")[None, :]
        spec = _conv1d(audio, self._basis[:, None, :], None, stride=128)
        bins = spec.shape[0] // 2
        f = np.sqrt(spec[:bins] ** 2 + spec[bins:] ** 2)
        f = np.maximum(_conv1d(f, w["conv0_w"], w["conv0_b"], 1, 1), 0)
        f = np.maximum(_conv1d(f, w["conv1_w"], w["conv1_b"], 2, 1), 0)
        f = np.maximum(_conv1d(f, w["conv2_w"], w["conv2_b"], 2, 1), 0)
        f = np.maximum(_conv1d(f, w["conv3_w"], w["conv3_b"], 1, 1), 0)
        h, c = self.state[0, 0], self.state[1, 0]
        gates = w["lstm_w_ih"] @ f[:, 0] + w["lstm_b_ih"] + w["lstm_w_hh"] @ h + w["lstm_b_hh"]
        i, fg, g, o = np.split(gates, 4)
        c = _sigmoid(fg) * c + _sigmoid(i) * np.tanh(g)
        h = _sigmoid(o) * np.tanh(c)
        self.state = np.stack([h, c])[:, None, :].astype(np.float32)
        return float(_sigmoid(self._out_w @ np.maximum(h, 0) + w["out_b"])[0])


class Segmenter:
    """100 ms 一帧喂进来（int16），切出一句句（int16，已经过高通和 AGC）。
    门槛 0.35 开始，掉到 0.2 以下才算安静（迟滞，免得句中轻声把句子切断）；
    停顿 ≥ 0.6 秒收尾；短于 0.25 秒的丢掉；最长 20 秒强制切；开头多带 0.3 秒。"""
    WIN = 512

    def __init__(self, thr=0.35, keep=0.20, min_silence=0.6, min_speech=0.25, max_speech=20.0, preroll=0.3):
        self.hp, self.agc, self.vad = HighPass(), AGC(), NumpySilero()
        self.thr, self.keep = thr, keep
        self.sil_n = int(min_silence * R / self.WIN)
        self.min_n = int(min_speech * R / self.WIN)
        self.max_n = int(max_speech * R / self.WIN)
        self.pre = deque(maxlen=int(preroll * R / self.WIN))
        self.buf = np.zeros(0, np.float32)
        self.cur, self.speech_n, self.quiet = None, 0, 0
        self.win_idx = 0                 # 已经处理过的 512 样本窗个数
        self.cur_start = 0               # 当前这句从第几个样本开始（批量处理上传的音频时用来算原始时间）
        self.starts = []                 # feed() 返回的每一句的起始样本，顺序和返回值一致

    def feed(self, frame_i16):
        """返回这一帧里收尾的句子列表（通常是空的）。"""
        x = self.agc(self.hp(frame_i16.astype(np.float32) / 32768))
        self.buf = np.concatenate([self.buf, x])
        out = []
        while len(self.buf) >= self.WIN:
            w, self.buf = self.buf[:self.WIN], self.buf[self.WIN:]
            p = self.vad.prob(w)
            self.win_idx += 1
            if self.cur is None:
                if p >= self.thr:
                    self.cur_start = (self.win_idx - 1 - len(self.pre)) * self.WIN
                    self.cur, self.speech_n, self.quiet = list(self.pre) + [w], 1, 0
                else:
                    self.pre.append(w)
                continue
            self.cur.append(w)
            if p >= self.keep:
                self.speech_n += 1
                self.quiet = 0
            else:
                self.quiet += 1
            if self.quiet >= self.sil_n or len(self.cur) >= self.max_n:
                if self.speech_n >= self.min_n:
                    seg = np.concatenate(self.cur[:len(self.cur) - self.quiet + 3])   # 尾巴留约 0.1 秒
                    out.append((np.clip(seg, -1, 1) * 32767).astype(np.int16))
                    self.starts.append(self.cur_start)
                self.cur, self.quiet = None, 0
                self.pre.clear()
        return out

    @property
    def busy(self):
        return self.cur is not None


# ---------------- 声音分类：转写前判断是不是人在说话 ----------------
SPEECH_KEYS = ("speech", "conversation", "narration", "babbling", "whispering")
MUSIC_KEYS = ("music", "singing", "lullaby", "mantra", "song", "choir", "rapping", "humming", "chant", "a capella")


class Tagger:
    def __init__(self, threads=2):
        import sherpa_onnx as so
        d = M / "sherpa-onnx-zipformer-small-audio-tagging-2024-04-15"
        self.t = so.AudioTagging(so.AudioTaggingConfig(
            model=so.AudioTaggingModelConfig(
                zipformer=so.OfflineZipformerAudioTaggingModelConfig(model=str(d / "model.int8.onnx")),
                num_threads=threads),
            labels=str(d / "class_labels_indices.csv"), top_k=40))

    def __call__(self, audio_i16):
        st = self.t.create_stream()
        st.accept_waveform(R, audio_i16.astype(np.float32) / 32768)
        r = self.t.compute(st)
        fam = lambda keys: max((e.prob for e in r if any(k in e.name.lower() for k in keys)), default=0.0)
        return {"speech": round(fam(SPEECH_KEYS), 3), "music": round(fam(MUSIC_KEYS), 3),
                "top": r[0].name if r else None}


def not_speech(tag):
    """按声音分类决定要不要丢掉；返回原因或 None。"""
    if tag["music"] >= 0.5 and tag["music"] > tag["speech"]:
        return f"音乐 / 视频（{tag['top']}）"
    if tag["speech"] < 0.2:
        return f"不像人声（{tag['top']}）"
    return None
