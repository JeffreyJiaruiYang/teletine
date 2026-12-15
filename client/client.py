"""吊坠电脑客户端：蓝牙收 Omi 固件的音频 → 按停顿切句 → 本地 Whisper 转写 → 网页 http://localhost:8765
   - 「欧米欧米」之后的话：一定交给本地 Qwen3（LM Studio）整理成 任务 / 记录 / 备忘
   - 你日常说的话（声纹判断是你）：攒一分钟交给 Qwen，只挑值得记的（--no-passive 关掉）
   - 所有转写都显示在网页「转写」里，并存到 data/transcripts/日期.jsonl，方便你审查

声纹（默认开，--no-voice-check 关掉）：录入你的声音后，只有你说的「欧米欧米」才会被处理（speaker.py）。
录音默认不存（--keep-audio 才存）。

协议（读自 Omi 固件 devkit/src/transport.c）：
- 音频服务  19B10000-E8F2-537E-4F6C-D104768A1214
- 音频数据  19B10001-...（notify）：每个包 = 2 字节包序号(小端) + 1 字节分片序号 + Opus 帧
- 编码类型  19B10002-...（read）：20 = Opus，16 kHz 单声道，每帧 160 采样（10 ms）
- 电量      标准电池服务 0x2A19

用法：run.bat（会把 Python 包和模型都放在 D 盘）
    python client.py                 # 自动找名字是 Friend / Omi 的设备
    python client.py --asr sensevoice   # 换转写引擎：qwen3（默认）/ sensevoice / whisper
    python client.py --keep-audio    # 同时把录音存成 wav（调试用）
    python client.py --llm-model qwen/qwen3-vl-8b   # 换模型（默认 4B，加了日期对照表后实测不比 8B 差）
"""
import argparse
import asyncio
import datetime as dt
import json
import queue
import re
import threading
from collections import deque
import wave
import slide_sound
from pathlib import Path

import av
from organizer import after_wake
import numpy as np
from bleak import BleakClient, BleakScanner

AUDIO_SVC = "19b10000-e8f2-537e-4f6c-d104768a1214"
AUDIO_DATA = "19b10001-e8f2-537e-4f6c-d104768a1214"
AUDIO_CODEC = "19b10002-e8f2-537e-4f6c-d104768a1214"
CTRL_CHAR = "5975796e-0001-4000-8000-000000000000"
BATTERY = "00002a19-0000-1000-8000-00805f9b34fb"
BUTTON = "23ba7925-0000-1000-7450-346eac492e92"     # 固件按键特征值：4 = 按下，5 = 松开
IMU_DATA = "32403791-0000-1000-7450-bf445e5829a2"   # 板载六轴 LSM6DS3TR-C 100 Hz 打包数据特征值
RATE = 16000

# Whisper 在噪音、视频声里常编的句子（训练数据里的字幕水印），直接丢掉
HALLU = re.compile(r"优优独播剧场|YoYo Television|字幕由|字幕提供|字幕志愿者|请不吝点赞|订阅.{0,6}频道|"
                   r"Amara\.org|明镜与点点|感谢观看|谢谢观看|Thank you for watching", re.I)
# 不带提示词时，真喊「欧米欧米」常被听成的样子（实测：蓝米、Remi）
WAKE_LIKE = re.compile(r"(?:欧|偶|噢|哦|鸥|呕|殴|蓝|兰|拉|罗|若|喽|楼|奥)\s*(?:米|咪|密|蜜|眯|迷)|"
                       r"o\s*-?\s*m\s*i|r[eo]m[iy]|omi|homie|army", re.I)

HERE = Path(__file__).resolve().parent
REC_DIR = HERE / "recordings"


class OpusDecoder:
    def __init__(self):
        self.ctx = av.CodecContext.create("opus", "r")
        self.ctx.sample_rate = RATE
        self.ctx.layout = "mono"
        # FFmpeg 的 Opus 解码器固定输出 48 kHz，重采样回 16 kHz int16
        self.rs = av.AudioResampler(format="s16", layout="mono", rate=RATE)

    def decode(self, frame: bytes) -> np.ndarray:
        out = []
        for f in self.ctx.decode(av.Packet(frame)):
            for g in self.rs.resample(f):
                out.append(g.to_ndarray().reshape(-1))
        return np.concatenate(out) if out else np.zeros(0, np.int16)


class Transcriber(threading.Thread):
    """按停顿切句：说话时一直攒着，停顿超过 pause_s 秒（或一句超过 max_s 秒）才整句交给 Whisper。

    每一句都交给 on_transcript（网页显示 + 存档）。然后分流：
    - 有「欧米欧米」→ on_command(唤醒词后面的话, 声纹分数, 是否是你)：一定记下来
    - 没有唤醒词、而且是你说的 → on_passive(这句话)：交给 Qwen 判断值不值得记
    """

    FRAME = RATE // 10                 # 100 ms 一帧，用来判断有没有在说话

    def __init__(self, asr_kind="auto", whisper_model="small", pause_s=1.0, max_s=25.0,
                 cmd_quiet_s=4.0, cmd_max_s=60.0):
        super().__init__(daemon=True)
        import asr_engines
        import audio_front
        self.asr = asr_engines.make(asr_kind, whisper_model)      # 见 asr_engines.py
        self.seg = audio_front.Segmenter()
        self.tagger = audio_front.Tagger()                        # 转写前判断是不是人在说话
        self.not_speech = audio_front.not_speech
        self.lock = threading.Lock()                              # 和上传处理共用模型时错开
        self.q = queue.Queue()
        self.pause_frames = int(pause_s * 10)
        self.cmd_quiet_s, self.cmd_max_s = cmd_quiet_s, cmd_max_s
        self.max_frames = int(max_s * 10)
        self.floor = 0.01              # 背景噪声水平，慢慢自适应
        self.cmd = None                # 正在收的指令：{"parts", "score", "me", "last"}
        self.audio_t = 0.0
        self.recent = deque(maxlen=20)  # 最近的转写 (时间, 话, 是不是你)，给 Qwen 当上下文
        self.ptt_down = False          # 按键是否按着（蓝牙回调里改）
        self.on_transcript = self.on_command = self.on_passive = None
        self.speaker = None            # speaker.Speaker，没有或没录入就不比对

    def feed(self, pcm):
        self.q.put(pcm)

    def frames(self):
        """把蓝牙送来的零碎音频整理成 100 ms 一帧。"""
        buf = np.zeros(0, np.int16)
        while True:
            buf = np.concatenate([buf, self.q.get()])
            while len(buf) >= self.FRAME:
                yield buf[: self.FRAME]
                buf = buf[self.FRAME:]

    def utterances(self):
        """切句：平时交给 audio_front.Segmenter（高通 + AGC + Silero VAD）；按住按键时整段收下。
        2026-12-11 以前是按音量切，杂音、摩擦声都会被切成一句交给转写。"""
        pre = deque(maxlen=4)                         # 按键按下前 0.4 秒（按住说话用）
        ptt, tail = None, 0
        for f in self.frames():
            # ---- 按住说话：按下到松开之间的声音整段收下，不管停顿 ----
            if self.ptt_down and ptt is None:
                ptt = [*pre, f]                          # 带上按下前 0.4 秒
                self.audio_t += 0.1
                continue
            if ptt is not None:
                ptt.append(f)
                self.audio_t += 0.1
                if not self.ptt_down:
                    tail += 1
                    if tail >= 4:                        # 松开后再收 0.4 秒（蓝牙音频比按键通知慢一点）
                        yield ("ptt", np.concatenate(ptt))
                        ptt, tail = None, 0
                        pre.clear()
                continue
            # ---- 平时：100 Hz 高通 → 分段 AGC → Silero VAD 切句（audio_front.py，照余音的参数） ----
            pre.append(f)
            self.audio_t += 0.1                          # 音频时间（秒），不受转写快慢影响
            for seg in self.seg.feed(f):
                yield seg
            if not self.seg.busy and int(self.audio_t * 10) % 5 == 0:
                yield None                               # 安静时每 0.5 秒给 run() 一次机会，关掉到时的指令窗口

    def check(self, audio):
        """返回 (声纹分数, 是不是你)。没开声纹或没录入时当作是你。"""
        if not self.speaker or self.speaker.me is None:
            return None, True
        score = self.speaker.score(audio)
        return score, score is not None and score >= self.speaker.threshold

    def context(self, minutes=3):
        """最近几分钟的转写（只取你说的），给 Qwen 理解前后文。"""
        cut = (dt.datetime.now() - dt.timedelta(minutes=minutes)).strftime("%H:%M:%S")
        return "\n".join(f"{t} {x}" for t, x, me in self.recent if me and t >= cut)

    def close_cmd(self):
        """指令窗口结束：把唤醒词之后说的所有话合成一条交给 on_command。
        声纹在这里用整段音频（唤醒词 + 后面的内容）来判断：只有「欧米欧米」那一秒太短，分数不准。"""
        c, self.cmd = self.cmd, None
        said = "".join(c["parts"]).strip("，, ")
        if len(said) < 2 or not self.on_command:
            return
        score, me = self.check(np.concatenate(c["audio"]))
        self.on_command(said, score, me, self.context())

    def handle_ptt(self, audio):
        """按住说话：按键本身就说明是你主动要记，不用唤醒词，也不比对声纹。"""
        if self.cmd:
            self.close_cmd()
        with self.lock:
            text = self.asr.text(audio, wake_hint=False)
        stamp = dt.datetime.now().strftime("%H:%M:%S")
        print(f"{stamp} ◉ {text or '（没听清）'}  （按键 {len(audio) / RATE:.1f} 秒）")
        if self.on_transcript:
            self.on_transcript({"time": stamp, "text": text or "（没听清）", "score": None, "me": True,
                                "ptt": True, "wake": bool(text), "secs": round(len(audio) / RATE, 1)})
        if text and not HALLU.search(text) and self.on_command:
            self.on_command(after_wake(text) or text, None, True, self.context())
        self.recent.append((stamp, text, True))

    def wake_is_real(self, audio):
        """只听到「欧米欧米」、后面没内容时，用不带唤醒词的提示词再转写一遍核对：
        真喊的话第二遍会听成「蓝米」「Remi」这类近音；提示词带出来的幻听，第二遍就没有了。"""
        if not self.asr.needs_wake_recheck:              # Qwen3-ASR / SenseVoice 不会被提示词带出唤醒词
            return True, ""
        again = self.asr.text(audio, wake_hint=False)
        return bool(WAKE_LIKE.search(again)), again

    def run(self):
        """指令窗口：听到唤醒词后不马上整理，继续收你接下来说的话，
        直到安静 cmd_quiet_s 秒或总共 cmd_max_s 秒，再合成一条（说一半停顿也不会被切断）。"""
        for audio in self.utterances():
            if isinstance(audio, tuple):                     # 按住说话的一整段：直接当指令
                self.handle_ptt(audio[1])
                continue
            if audio is None:                                # 安静的心跳：看看指令窗口该不该关
                if self.cmd and (self.audio_t - self.cmd["last"] >= self.cmd_quiet_s
                                 or self.audio_t - self.cmd["start"] >= self.cmd_max_s):
                    self.close_cmd()
                continue
            with self.lock:
                tag = self.tagger(audio)
            why = self.not_speech(tag)
            if why:                                          # 音乐、视频、杂音：不交给转写，只在网页上记一笔
                stamp = dt.datetime.now().strftime("%H:%M:%S")
                print(f"{stamp} ⊘ （{why}）")
                if self.on_transcript:
                    self.on_transcript({"time": stamp, "text": f"（{why}）", "score": None, "me": False,
                                        "drop": why, "wake": False, "secs": round(len(audio) / RATE, 1)})
                continue
            with self.lock:
                text = self.asr.text(audio, wake_hint=True)
            if not text:
                continue
            stamp = dt.datetime.now().strftime("%H:%M:%S")
            with self.lock:
                score, me = self.check(audio)
            said = after_wake(text)
            drop = None                                      # 丢掉的原因（网页上显示，方便你审查）
            if HALLU.search(text):
                drop = "幻听"
            elif said == "":                                 # 只有「欧米欧米」：核对是不是提示词带出来的
                real, again = self.wake_is_real(audio)
                if not real:
                    drop = f"幻听（复核听到：{again or '无'}）"
            if drop:
                said = None
            in_cmd = drop is None and said is None and self.cmd is not None and me   # 指令窗口里你接着说的话
            tag = "⊘" if drop else "★" if said is not None else ("+" if in_cmd else ("·" if me else "✗"))
            print(f"{stamp} {tag} {text}" + (f"  （声纹 {score:.2f}）" if score is not None else "")
                  + (f"  [{drop}]" if drop else ""))
            if self.on_transcript:
                self.on_transcript({"time": stamp, "text": text, "score": score, "me": me, "drop": drop,
                                    "wake": said is not None, "cont": in_cmd, "secs": round(len(audio) / RATE, 1)})
            if drop:
                continue
            if said is not None:
                if self.cmd:                                 # 又喊了一次唤醒词：先把上一条收掉
                    self.close_cmd()
                # 先开窗口，是不是你等窗口结束时用整段音频判断
                self.cmd = {"parts": [said], "audio": [audio], "start": self.audio_t, "last": self.audio_t}
            elif in_cmd:
                self.cmd["parts"].append("，" + text)
                self.cmd["audio"].append(audio)
                self.cmd["last"] = self.audio_t
            elif me and self.on_passive:
                self.on_passive(text)
            self.recent.append((stamp, text, me))


async def find_device(name_hint):
    print("[蓝牙] 扫描中……（确认吊坠已开机，并且没有连着手机 App）")
    devs = await BleakScanner.discover(timeout=8.0, return_adv=True)
    for d, adv in devs.values():
        name = d.name or adv.local_name or ""
        if (name_hint and name_hint.lower() in name.lower()) or \
           (not name_hint and (AUDIO_SVC in [u.lower() for u in adv.service_uuids] or
                               name.lower().startswith(("friend", "omi", "teletine", "yuyin")))):
            print(f"[蓝牙] 找到 {name}  {d.address}  信号 {adv.rssi} dBm")
            return d
    return None


def log_battery(pct):
    f = HERE / "data" / "battery.csv"
    f.parent.mkdir(exist_ok=True)
    new = not f.exists()
    with f.open("a", encoding="utf-8") as fh:
        if new:
            fh.write("time,percent\n")
        fh.write(f"{dt.datetime.now():%Y-%m-%d %H:%M},{pct}\n")


ENROLL = {"need": 0, "buf": []}     # 网页点「录入」后，从音频流里收集这么多采样
ACTIVE_DETECTOR = {"ref": None, "imu_ok": False}
ACTIVE_BLE = {"client": None, "encrypted": False, "unbind_paused": False}


def decode_tb1_bundle(data: bytearray):
    """Parse Teletine TB1 audio bundle: [seq16 LE, 0xFF, count, (len8, frame) x count]."""
    if len(data) < 5 or data[2] != 0xFF:
        return None
    count = data[3]
    if count < 1 or count > 8:
        return None
    frames = []
    pos = 4
    for _ in range(count):
        if pos >= len(data):
            return None
        flen = data[pos]
        pos += 1
        if flen == 0 or pos + flen > len(data):
            return None
        frames.append(bytes(data[pos:pos + flen]))
        pos += flen
    return frames if pos == len(data) else None


async def _ensure_ble_encrypted(c: BleakClient, push=None):
    """Detect encrypted Teletine/Yuyin firmware and trigger Windows pairing if needed."""
    has_ctrl = any(
        ch.uuid.lower() == CTRL_CHAR
        for svc in c.services
        for ch in svc.characteristics
    )
    if not has_ctrl:
        return False
    try:
        await c.read_gatt_char(CTRL_CHAR)
        return True
    except Exception:
        print("[蓝牙] 检测到加密固件，正在请求系统配对（如弹出 Windows 配对提示请点「允许」）…")
        if push:
            await push({"type": "status", "state": "pairing"})
        try:
            await c.pair()
        except TypeError:
            await c.pair(protection_level=1)
        except Exception as pe:
            raise RuntimeError(
                f"蓝牙加密配对失败（{pe}）：若吊坠已绑定其他手机，请先在原手机 App 点「解除绑定」"
            ) from pe
        await c.read_gatt_char(CTRL_CHAR)
        return True


async def stream_once(dev, asr, push, keep_audio):
    """连一次吊坠，一直收到断开为止。每次连接一个 wav 文件。"""
    wf, path = None, None
    started = dt.datetime.now()
    session = started.strftime("%Y%m%d-%H%M%S" if keep_audio else "%Y%m%d-%H%M%S-%f")
    detector = slide_sound.FusionDetector()
    ACTIVE_DETECTOR["ref"] = detector
    ACTIVE_DETECTOR["imu_ok"] = False
    clicks = []
    live_hits = []
    if keep_audio:
        REC_DIR.mkdir(exist_ok=True)
        path = REC_DIR / f"{session}.wav"
        wf = wave.open(str(path), "wb")
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(RATE)
    dec = OpusDecoder()
    t0 = asyncio.get_running_loop().time()
    st = {"pkts": 0, "lost": 0, "last": None, "acc": [], "frag": bytearray(), "last_frag": -1}

    def handle_opus_frame(frame_bytes: bytes):
        if not frame_bytes:
            return
        try:
            pcm = dec.decode(frame_bytes)
        except Exception:
            return
        if len(pcm) == 0:
            return
        detector.feed_audio(pcm)
        if wf:
            wf.writeframes(pcm.tobytes())
        st["acc"].append(pcm)
        if ENROLL["need"] > 0:
            ENROLL["buf"].append(pcm)
            ENROLL["need"] -= len(pcm)
        if asr:
            asr.feed(pcm)

    def on_audio(_, data: bytearray):
        if len(data) <= 3:
            return
        idx = data[0] | (data[1] << 8)
        frag = data[2]
        if st["last"] is not None and idx != (st["last"] + 1) & 0xFFFF:
            st["lost"] += (idx - st["last"] - 1) & 0xFFFF
        st["last"] = idx
        st["pkts"] += 1
        # TB1 batched packet: 2~5 Opus frames packed in one BLE notification
        if frag == 0xFF:
            if st["frag"]:
                handle_opus_frame(bytes(st["frag"]))
                st["frag"].clear()
                st["last_frag"] = -1
            frames = decode_tb1_bundle(data)
            if frames:
                for fr in frames:
                    handle_opus_frame(fr)
            return
        # Standard Omi framing: frag == 0 starts a new frame, frag > 0 continues it
        if frag == 0:
            if st["frag"]:
                handle_opus_frame(bytes(st["frag"]))
                st["frag"].clear()
            st["frag"].extend(data[3:])
            st["last_frag"] = 0
            # Typical single-packet 10 ms Opus frame (~35..80 bytes) decodes right away
            if len(data) < 180:
                handle_opus_frame(bytes(st["frag"]))
                st["frag"].clear()
                st["last_frag"] = -1
        elif frag == st["last_frag"] + 1:
            st["frag"].extend(data[3:])
            st["last_frag"] = frag
        else:
            st["frag"].clear()
            st["last_frag"] = -1

    def on_imu(_, data: bytearray):
        parsed = slide_sound.parse_imu_packet(bytes(data))
        if parsed is None:
            return
        _, rate_hz, samples = parsed
        for hit in detector.feed_imu(samples, rate_hz=rate_hz):
            clicks.append((session, hit["sample"], dt.date.today().isoformat(), hit["kind"]))
            live_hits.append(hit)
            kind_cn = {"slide": "推牌", "spin": "旋牌", "slide_quiet": "轻推"}.get(hit["kind"], hit["kind"])
            print(f"[推牌] {kind_cn}  conf={hit['conf']:.2f}  jerk={hit['jerk']}g  gyro={hit['gyro']}°/s  snr={hit['snr']}")

    async with BleakClient(dev, timeout=20.0) as c:
        ble_encrypted = await _ensure_ble_encrypted(c, push=push)
        ACTIVE_BLE["client"] = c
        ACTIVE_BLE["encrypted"] = ble_encrypted

        # Opt into TB1 audio batching (~25 pkt/s instead of 100 pkt/s); gracefully falls back on legacy/Yuyin firmware
        tb1_ok = False
        try:
            await c.write_gatt_char(AUDIO_CODEC, b"TB\x01", response=True)
            tb1_ok = True
            print("[蓝牙] 已开启 TB1 音频合包（低包率省电模式）")
        except Exception:
            print("[蓝牙] 使用标准 100 包/秒 Omi 音频流")

        battery = None
        try:
            battery = (await c.read_gatt_char(BATTERY))[0]
        except Exception:
            pass
        await c.start_notify(AUDIO_DATA, on_audio)
        try:
            await c.start_notify(IMU_DATA, on_imu)
            ACTIVE_DETECTOR["imu_ok"] = True
            await push({"type": "status", "imu": "on", "encrypted": ble_encrypted, "tb1": tb1_ok})
            print("[六轴] 已订阅 100 Hz 六轴 IMU：启用六轴 + 麦克风融合推牌计数")
        except Exception:
            ACTIVE_DETECTOR["imu_ok"] = False
            await push({"type": "status", "imu": "off", "encrypted": ble_encrypted, "tb1": tb1_ok})
            print("[六轴] 当前固件未开启六轴 IMU 服务，推牌计数暂停（请刷写新版 omi_devkit1_softoff.uf2）")
        if asr:
            def on_button(_, data: bytearray):
                state = data[0] if data else 0
                if state == 4:
                    asr.ptt_down = True
                elif state == 5:
                    asr.ptt_down = False
            try:
                await c.start_notify(BUTTON, on_button)
                print("[按键] 已订阅：按住说话，松开就记")
            except Exception:
                print("[按键] 这个固件没有按键服务，只能用唤醒词")
        mode_tag = f"{'🔒 加密' if ble_encrypted else '明文'}{' · TB1合包' if tb1_ok else ''}"
        print(f"[蓝牙] 已连接（{mode_tag}）" + (f"，录音写入 {path}" if wf else "（不存录音）"))
        await push({"type": "status", "state": "connected", "battery": battery,
                    "encrypted": ble_encrypted, "tb1": tb1_ok, "error": "",
                    "imu": "on" if ACTIVE_DETECTOR["imu_ok"] else "off", "secs": 0, "lost": 0})
        n = 0
        try:
            while c.is_connected and not ACTIVE_BLE["unbind_paused"]:
                await asyncio.sleep(0.1)          # 每 0.1 秒给网页一个音量
                if clicks:
                    batch = clicks[:]
                    await asyncio.to_thread(slide_sound.save, batch)
                    del clicks[:len(batch)]
                if live_hits:
                    evts = live_hits[:]
                    del live_hits[:len(evts)]
                    await push({
                        "type": "slide",
                        "events": evts,
                        "today": await asyncio.to_thread(slide_sound.today_breakdown),
                    })
                cal_done = detector.check_calibration_done()
                if cal_done is not None:
                    print(f"[校准] 完成 {cal_done}")
                    await push({"type": "slide_calib", "state": "done", **cal_done})
                pcm = np.concatenate(st["acc"]) if st["acc"] else np.zeros(1, np.int16)
                st["acc"] = []
                x = pcm.astype(np.float32) / 32768
                await push({"type": "level", "rms": float(np.sqrt(np.mean(x ** 2))),
                            "peak": float(np.abs(x).max()),
                            "imu": detector.live if ACTIVE_DETECTOR["imu_ok"] else None})
                n += 1
                if n % 6000 == 1:                 # 每 10 分钟读一次电量，记到 data/battery.csv
                    try:
                        battery = (await c.read_gatt_char(BATTERY))[0]
                        log_battery(battery)
                    except Exception:
                        pass
                if n % 10 == 0:
                    await push({"type": "status", "state": "connected", "battery": battery,
                                "encrypted": ble_encrypted, "tb1": tb1_ok,
                                "imu": "on" if ACTIVE_DETECTOR["imu_ok"] else "off",
                                "secs": asyncio.get_running_loop().time() - t0, "lost": st["lost"]})
        finally:
            ACTIVE_BLE["client"] = None
            ACTIVE_BLE["encrypted"] = False
            ACTIVE_DETECTOR["ref"] = None
            ACTIVE_DETECTOR["imu_ok"] = False
            if clicks:
                slide_sound.save(clicks)
            if wf:
                wf.close()
                print(f"[录音] 已保存 {path}")


async def main(args):
    if args.unbind:
        dev = await find_device(args.name)
        if not dev:
            print("[蓝牙] 未找到吊坠，请确认已开机")
            return
        async with BleakClient(dev, timeout=20.0) as c:
            await _ensure_ble_encrypted(c)
            await c.write_gatt_char(CTRL_CHAR, bytes([0x01]), response=True)
            print("[蓝牙] 已发送解除绑定指令（0x01），吊坠现在可被其他手机/App 配对连接")
        return
    import web
    import days
    web.llm.update(url=args.llm_url, model=args.llm_model)
    if args.keep_transcripts_days:
        print(f"[转写] 保留期 {args.keep_transcripts_days} 天，清掉了 {days.prune(args.keep_transcripts_days)} 天更早的原文")
    await web.start(args.port, lan=args.lan)
    push = web.broadcast

    async def handle_slide_calib(action, secs):
        det = ACTIVE_DETECTOR["ref"]
        if action == "reset":
            if det is not None:
                det.model.reset()
            else:
                slide_sound.FusionModel.load().reset()
            await push({"type": "slide_calib", "state": "reset"})
            return {"ok": True, "pos": 0, "neg": 0, "active": False}
        if det is None or not ACTIVE_DETECTOR["imu_ok"]:
            return {"error": "未检测到六轴 IMU 数据流，请先连接并刷写新版固件"}
        det.start_calibration(action, secs=secs)
        await push({"type": "slide_calib", "state": "recording", "label": action, "secs": secs})
        return {"ok": True, "label": action, "secs": secs}

    web.on_slide_calib = handle_slide_calib
    loop = asyncio.get_running_loop()
    asr = None
    if not args.no_asr:
        asr = Transcriber(args.asr, args.model)
        import organizer

        if not args.no_voice_check:               # 声纹比对默认开：只处理你本人说的唤醒词
            import speaker
            asr.speaker = speaker.Speaker(args.voice_threshold)
            await push({"type": "status", "voice": "on", "enrolled": asr.speaker.me is not None})
        else:
            await push({"type": "status", "voice": "off"})

        # ---- 所有转写：存档 + 推到网页，方便你审查 ----
        def save_transcript(t, day=None):
            if args.no_save_others and not t.get("me", True):
                return                                   # 用户选择不存别人说的话
            f = HERE / "data" / "transcripts" / f"{day or dt.date.today()}.jsonl"
            f.parent.mkdir(parents=True, exist_ok=True)
            with f.open("a", encoding="utf-8") as fh:
                fh.write(json.dumps(t, ensure_ascii=False) + "\n")

        async def transcript(t):
            save_transcript(t)
            await push({"type": "transcript", **t})

        # ---- 你说的普通话：攒一会儿（最多 1 分钟或 6 句）一起交给 Qwen 判断值不值得记 ----
        passive = {"buf": [], "t0": None}

        async def passive_flusher():
            while True:
                await asyncio.sleep(10)
                b = passive["buf"]
                if b and (len(b) >= 6 or loop.time() - passive["t0"] >= 60):
                    text, at = "\n".join(b), passive["at"]
                    passive["buf"] = []
                    for item in await organizer.handle_passive(text, args.llm_url, args.llm_model, at, asr.context(10)):
                        await push({"type": "item", "item": item})

        def on_passive(text):
            if not passive["buf"]:
                passive["t0"], passive["at"] = loop.time(), dt.datetime.now().strftime("%Y-%m-%d %H:%M")
            passive["buf"].append(text)

        asr.on_transcript = lambda t: asyncio.run_coroutine_threadsafe(transcript(t), loop)
        asr.on_passive = lambda text: loop.call_soon_threadsafe(on_passive, text)
        if not args.no_passive:
            asyncio.create_task(passive_flusher())

        async def command(said, score, ok, context=""):
            stamp = dt.datetime.now().strftime("%H:%M:%S")
            await push({"type": "heard", "time": stamp, "text": said, "score": score, "ok": ok})
            if not ok:
                return                                    # 不是你的声音：丢掉
            item = await organizer.handle(said, args.llm_url, args.llm_model, context=context)
            await push({"type": "item", "item": item})

        async def enroll():
            if asr.speaker is None:
                await push({"type": "enroll", "state": "failed", "error": "声纹比对已关闭（启动时用了 --no-voice-check）"})
                return
            ENROLL["buf"], ENROLL["need"] = [], RATE * 25
            await push({"type": "enroll", "state": "recording", "secs": 25})
            while ENROLL["need"] > 0:
                await asyncio.sleep(0.5)
            pcm = np.concatenate(ENROLL["buf"])
            try:
                n = await loop.run_in_executor(None, asr.speaker.enroll, pcm)
                await push({"type": "enroll", "state": "done", "segments": n})
                await push({"type": "status", "enrolled": True})
            except ValueError as e:
                await push({"type": "enroll", "state": "failed", "error": str(e)})

        web.on_enroll = enroll
        asr.on_command = lambda said, score, ok, ctx: asyncio.run_coroutine_threadsafe(command(said, score, ok, ctx), loop)
        asr.start()

        # ---- 手机先存后传的音频（upload.py）：按原始时间走同样的流程 ----
        import upload

        async def upload_command(said, at):
            item = await organizer.handle(said, args.llm_url, args.llm_model, at=at)
            await push({"type": "item", "item": item})

        async def upload_passive(text, at):
            if args.no_passive:
                return
            for item in await organizer.handle_passive(text, args.llm_url, args.llm_model, at):
                await push({"type": "item", "item": item})

        uploads = upload.Uploads(asr.asr, asr.tagger, asr.not_speech, asr.speaker, asr.lock, loop, push,
                                 upload_command, upload_passive, save_transcript)
        uploads.start()
        web.on_upload = uploads.add
    import organizer as org

    async def llm_keeper():
        """每分钟看一次 LM Studio：没开就（只试一次）自动启动；开着就把待整理的补整理掉。"""
        tried = False
        while True:
            ready = await org.llm_ready(args.llm_url)
            if not ready and not tried and not args.no_lms_autostart:
                tried = True
                await push({"type": "status", "llm": "starting"})
                await loop.run_in_executor(None, org.start_lmstudio, args.llm_model)
                ready = await org.llm_ready(args.llm_url)
            if ready:
                for item in await org.process_pending(args.llm_url, args.llm_model):
                    await push({"type": "item", "item": item})
            pending = sum(i["kind"] == "pending" for i in org.load())
            await push({"type": "status", "llm": "ready" if ready else "off", "pending": pending})
            await asyncio.sleep(60)

    async def handle_unbind():
        c = ACTIVE_BLE.get("client")
        if c is None or not c.is_connected:
            return {"error": "当前未连接吊坠"}
        if not ACTIVE_BLE.get("encrypted"):
            return {"error": "当前固件未开启加密绑定"}
        try:
            await c.write_gatt_char(CTRL_CHAR, bytes([0x01]), response=True)
        except Exception as e:
            return {"error": f"发送解绑指令失败：{e}"}
        ACTIVE_BLE["unbind_paused"] = True
        print("[蓝牙] 已解除绑定并暂停自动重连，现在可由其他手机/App 配对连接")
        await push({"type": "status", "state": "unbound", "encrypted": False, "tb1": False, "error": ""})
        return {"ok": True}

    async def handle_reconnect():
        ACTIVE_BLE["unbind_paused"] = False
        await push({"type": "status", "state": "scanning", "error": ""})
        return {"ok": True}

    web.on_unbind = handle_unbind
    web.on_reconnect = handle_reconnect

    asyncio.create_task(llm_keeper())

    while True:                                   # 断了就重新找、重新连
        if ACTIVE_BLE["unbind_paused"]:
            await asyncio.sleep(1)
            continue
        await push({"type": "status", "state": "scanning"})
        dev = await find_device(args.name)
        if not dev:
            await asyncio.sleep(3)
            continue
        try:
            await stream_once(dev, asr, push, args.keep_audio)
        except Exception as e:
            print(f"[蓝牙] 断开或连接失败：{e}")
            await push({"type": "status", "state": "disconnected", "encrypted": False, "tb1": False, "error": str(e)})
            await asyncio.sleep(3)
            continue
        if not ACTIVE_BLE["unbind_paused"]:
            await push({"type": "status", "state": "disconnected", "encrypted": False, "tb1": False})
        await asyncio.sleep(2)


if __name__ == "__main__":
    ap = argparse.ArgumentParser()
    ap.add_argument("--name", help="设备名的一部分，默认找 Teletine / Yuyin / Friend / Omi")
    ap.add_argument("--unbind", action="store_true", help="连上已配对的加密吊坠后发送解除绑定指令（0x01）并退出")
    ap.add_argument("--asr", default="auto", choices=["auto", "qwen3", "sensevoice", "whisper"],
                    help="转写引擎：auto 默认（SenseVoice 把关 + Qwen3）/ qwen3 / sensevoice 最快最小 / whisper 原来的")
    ap.add_argument("--model", default="small", help="--asr whisper 时用的 Whisper 模型：tiny/base/small/medium")
    ap.add_argument("--no-asr", action="store_true", help="只录音，不转写")
    ap.add_argument("--port", type=int, default=8765, help="网页端口")
    ap.add_argument("--keep-audio", action="store_true", help="把录音存成 wav（默认不存）")
    ap.add_argument("--no-voice-check", action="store_true", help="关掉声纹比对：谁说唤醒词都算（默认只认你）")
    ap.add_argument("--voice-threshold", type=float, default=0.45, help="声纹相似度阈值，越大越严")
    ap.add_argument("--llm-url", default="http://localhost:1234/v1", help="LM Studio 本地服务地址")
    ap.add_argument("--llm-model", default="qwen/qwen3-vl-4b", help="LM Studio 里的模型名")
    ap.add_argument("--lan", action="store_true", help="对局域网开放（给手机 App 用），局域网请求要带 data/phone_token.txt 里的口令")
    ap.add_argument("--keep-transcripts-days", type=int, default=0,
                    help="转写原文保留几天（默认 0 = 永久保留；摘要和「今天」不删）")
    ap.add_argument("--no-save-others", action="store_true", help="声纹判断不是你说的话不存原文")
    ap.add_argument("--no-passive", action="store_true", help="只记「欧米欧米」的指令，不从日常说话里自动挑")
    ap.add_argument("--no-lms-autostart", action="store_true", help="LM Studio 没开时不要自动启动它")
    try:
        asyncio.run(main(ap.parse_args()))
    except KeyboardInterrupt:
        pass
