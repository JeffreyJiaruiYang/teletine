"""手机先存后传的音频：收到就按「录音时的原始时间」走一遍和实时一样的流程。

手机 App 把吊坠的蓝牙包原样存成小块文件（.tln），连得上电脑就 POST /api/upload 传上来。
文件格式（小端）：
  b"TLN1"
  重复：u8 类型 | u64 毫秒时间戳（Unix） | u16 长度 | 内容
    类型 1 = 音频包（和蓝牙通知一样：2 字节包序号 + 1 字节分片号 + 一帧 Opus）
    类型 2 = 按键（1 字节：4 按下 / 5 松开）
收到后存进 data/inbox/，后台线程逐个处理：解码 → 高通 + AGC + Silero VAD 切句 → 声音分类 →
转写 → 唤醒指令 / 被动整理（都带原始时间），转写写进那一天的 data/transcripts/日期.jsonl。
处理完挪到 data/inbox/done/。
"""
import asyncio
import datetime as dt
import json
import queue
import struct
import threading
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
INBOX = HERE / "data" / "inbox"
R = 16000
MAGIC = b"TLN1"


def parse(blob):
    """返回 [(类型, 毫秒时间戳, 内容)]。"""
    if blob[:4] != MAGIC:
        raise ValueError("不是 TLN1 文件")
    out, i = [], 4
    while i + 11 <= len(blob):
        kind, ms, n = struct.unpack_from("<BQH", blob, i)
        i += 11
        out.append((kind, ms, blob[i:i + n]))
        i += n
    return out


def build(records):
    """测试和模拟上传用：[(类型, 毫秒, bytes)] → TLN1 文件内容。"""
    return MAGIC + b"".join(struct.pack("<BQH", k, ms, len(b)) + b for k, ms, b in records)


def runs(records, gap_ms=1500):
    """把音频包按时间连成一段段（中间断开超过 1.5 秒就分开），每段：(起始毫秒, [opus 帧])。"""
    out, cur, last = [], None, None
    for kind, ms, b in records:
        if kind != 1 or len(b) <= 3:
            continue
        if cur is None or ms - last > gap_ms:
            cur = [ms, []]
            out.append(cur)
        cur[1].append(bytes(b[3:]))
        last = ms
    return out


class Uploads(threading.Thread):
    """后台处理 inbox 里的上传。和实时转写共用模型，用 lock 错开（sherpa 的识别器不保证多线程安全）。"""

    def __init__(self, asr, tagger, not_speech, speaker, lock, loop, push, on_command, on_passive, save_transcript):
        super().__init__(daemon=True)
        self.asr, self.tagger, self.not_speech, self.speaker = asr, tagger, not_speech, speaker
        self.lock, self.loop, self.push = lock, loop, push
        self.on_command, self.on_passive, self.save_transcript = on_command, on_passive, save_transcript
        self.q = queue.Queue()
        INBOX.mkdir(parents=True, exist_ok=True)
        (INBOX / "done").mkdir(exist_ok=True)
        for f in sorted(INBOX.glob("*.tln")):           # 上次没处理完的
            self.q.put(f)

    def add(self, name, blob):
        f = INBOX / f"{name}.tln"
        if f.exists() or (INBOX / "done" / f.name).exists():
            return False                                  # 手机重传：已经收过
        parse(blob)                                       # 格式不对就报错，不落盘
        f.write_bytes(blob)
        self.q.put(f)
        return True

    def _save(self, t, day):
        """写进那天的转写，并像实时转写一样推给网页（网页不用刷新就能看到）。"""
        self.save_transcript(t, day)
        asyncio.run_coroutine_threadsafe(self.push({"type": "transcript", **t}), self.loop)

    def run(self):
        while True:
            f = self.q.get()
            try:
                self.process(f)
                f.replace(INBOX / "done" / f.name)
            except Exception as e:
                print(f"[上传] 处理 {f.name} 出错：{e}")

    # ---------------- 和实时一样的流程，只是时间用原始的 ----------------
    def process(self, f):
        from audio_front import Segmenter
        from client import OpusDecoder
        from organizer import after_wake
        recs = parse(f.read_bytes())
        n = 0
        for start_ms, frames in runs(recs):
            dec, seg = OpusDecoder(), Segmenter()
            pcm = np.concatenate([dec.decode(fr) for fr in frames] or [np.zeros(0, np.int16)])
            utts = []
            for i in range(0, len(pcm), 1600):
                for u in seg.feed(pcm[i:i + 1600]):
                    utts.append(u)
            for u in seg.feed(np.zeros(R * 2, np.int16)):
                utts.append(u)
            t0 = dt.datetime.fromtimestamp(start_ms / 1000)
            cmd = None
            for u, s0 in zip(utts, seg.starts):
                at = t0 + dt.timedelta(seconds=s0 / R)
                end = at + dt.timedelta(seconds=len(u) / R)
                with self.lock:
                    why = self.not_speech(self.tagger(u))
                    text = "" if why else self.asr.text(u)
                    score, me = (None, True)
                    if not why and self.speaker and self.speaker.me is not None:
                        score = self.speaker.score(u)
                        me = score is not None and score >= self.speaker.threshold
                if why:
                    self._save({"time": at.strftime("%H:%M:%S"), "text": f"（{why}）", "me": False,
                                          "drop": why, "secs": round(len(u) / R, 1), "src": "phone"}, at.date())
                    continue
                if not text:
                    continue
                said = after_wake(text)
                self._save({"time": at.strftime("%H:%M:%S"), "text": text, "score": score, "me": me,
                                      "wake": said is not None, "secs": round(len(u) / R, 1), "src": "phone"}, at.date())
                n += 1
                # 指令窗口：唤醒词之后 4 秒内接着说的话合成一条
                if cmd and (said is not None or (at - cmd["end"]).total_seconds() > 4 or not me):
                    self._command(cmd)
                    cmd = None
                if said is not None and me:
                    cmd = {"parts": [said], "at": at, "end": end}
                elif cmd:
                    cmd["parts"].append("，" + text)
                    cmd["end"] = end
                elif me:
                    self._passive(text, at)
            if cmd:
                self._command(cmd)
        print(f"[上传] {f.name}：转写 {n} 句")
        asyncio.run_coroutine_threadsafe(self.push({"type": "upload", "file": f.name, "lines": n}), self.loop)

    def _command(self, cmd):
        said = "".join(cmd["parts"]).strip("，, ")
        if len(said) >= 2:
            asyncio.run_coroutine_threadsafe(self.on_command(said, cmd["at"].strftime("%Y-%m-%d %H:%M")), self.loop)

    def _passive(self, text, at):
        asyncio.run_coroutine_threadsafe(self.on_passive(text, at.strftime("%Y-%m-%d %H:%M")), self.loop)
