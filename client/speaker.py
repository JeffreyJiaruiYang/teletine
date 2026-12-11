"""声纹：只认你的声音。模型是 3D-Speaker 的 CAM++（中文，16 kHz），用 sherpa-onnx 在本地跑。

录入：把 20 秒左右你说话的音频切成 3 秒一段，每段算一个声纹向量，取平均，存 data/voiceprint.npy
比对：一段音频的声纹和你的做余弦相似度，>= 阈值就算是你
"""
from pathlib import Path

import numpy as np
import sherpa_onnx

HERE = Path(__file__).resolve().parent
MODEL = HERE / "models" / "campplus_zh.onnx"
PRINT = HERE / "data" / "voiceprint.npy"
RATE = 16000


class Speaker:
    def __init__(self, threshold=0.45):
        cfg = sherpa_onnx.SpeakerEmbeddingExtractorConfig(model=str(MODEL), num_threads=2)
        self.ex = sherpa_onnx.SpeakerEmbeddingExtractor(cfg)
        self.threshold = threshold
        self.me = np.load(PRINT) if PRINT.exists() else None

    def embed(self, pcm: np.ndarray):
        """pcm: int16 或 float32，16 kHz。返回单位向量；太短返回 None。"""
        x = pcm.astype(np.float32)
        if pcm.dtype == np.int16:
            x /= 32768
        x = trim_silence(x)
        if len(x) < RATE * 1.0:                 # 有效语音不到 1 秒，不可靠
            return None
        s = self.ex.create_stream()
        s.accept_waveform(RATE, x)
        s.input_finished()
        v = np.array(self.ex.compute(s), np.float32)
        return v / (np.linalg.norm(v) + 1e-9)

    def enroll(self, pcm: np.ndarray):
        """录入：3 秒一段算声纹再平均。返回用上的段数。"""
        vs = [v for i in range(0, len(pcm) - RATE * 3 + 1, RATE * 3)
              if (v := self.embed(pcm[i:i + RATE * 3])) is not None]
        if len(vs) < 2:
            raise ValueError("有效语音太少，请连续说话 20 秒左右")
        me = np.mean(vs, axis=0)
        self.me = me / np.linalg.norm(me)
        PRINT.parent.mkdir(exist_ok=True)
        np.save(PRINT, self.me)
        return len(vs)

    def score(self, pcm: np.ndarray):
        """和你的声纹的相似度（-1~1）；没录入或音频太短返回 None。"""
        if self.me is None:
            return None
        v = self.embed(pcm)
        return None if v is None else float(v @ self.me)


def trim_silence(x: np.ndarray, frame=320):
    """去掉安静的帧（20 ms 一帧，能量低于最大值的 10%），只留说话部分。"""
    n = len(x) // frame
    if n == 0:
        return x
    f = x[: n * frame].reshape(n, frame)
    e = np.sqrt((f ** 2).mean(axis=1))
    return f[e > max(e.max() * 0.1, 0.01)].reshape(-1)
