"""6-Axis IMU (100 Hz) + 16 kHz Microphone fusion detector for Omi fidget-slider counting.

Architecture:
  - Hard IMU gate: requires onboard LSM6DS3TR-C 6-axis BLE stream (no noisy mic-only fallback).
    Typing on a keyboard, clicking a mouse, or speaking while worn produces ~0 IMU shock -> 0 false positives.
  - Multimodal fusion:
      * IMU (100 Hz) tracks gravity, dynamic linear acceleration, sample-to-sample shock (jerk),
        and 3-axis angular velocity / integrated twist angle.
      * Audio (16 kHz mono PCM16) sits in a 3 s rolling buffer; for each IMU candidate event at t_evt,
        we extract acoustic transient features (SNR, crest factor, decay ratio, HF energy, 8-band log spectrum)
        in [t_evt - 120 ms, t_evt + 120 ms] to tolerate BLE packet arrival jitter.
  - Two operating modes:
      1. Out-of-the-box physics rules (slide+click fusion, quiet snap, and silent 360-deg spin/pivot).
      2. 1-click web calibration (records positive slide/spin samples & optional negative interference samples,
         fits a lightweight regularized numpy logistic / prototype model saved to data/slide_fusion_model.json).
"""
from collections import deque
import datetime as dt
import json
import math
import sqlite3
import struct
import time
from pathlib import Path

import numpy as np

HERE = Path(__file__).resolve().parent
DB = HERE / "data" / "slide_sound.sqlite3"
MODEL_PATH = HERE / "data" / "slide_fusion_model.json"

AUDIO_RATE = 16000
IMU_RATE = 100
IMU_DT = 1.0 / IMU_RATE
REARM_SEC = 0.28                 # minimum spacing between counted fidget actions
REARM_SAMPLES = int(AUDIO_RATE * REARM_SEC)
POST_WAIT_SEC = 0.14             # wait after IMU peak so post-window & audio packets arrive

# 8-band log spectrum edges (Hz) for 30 ms click window (480 samples -> ~33 Hz bin)
BAND_EDGES_HZ = (0, 400, 800, 1500, 2500, 4000, 5500, 7000, 8000)


def parse_imu_packet(data: bytes):
    """Parse 124-byte batched BLE IMU packet -> (seq, rate_hz, samples (N,6) float32 [ax,ay,az g, gx,gy,gz dps])."""
    if len(data) < 4:
        return None
    seq, rate_hz, count = struct.unpack_from("<HBB", data, 0)
    expected = 4 + count * 12
    if count == 0 or len(data) < expected:
        return None
    raw = np.frombuffer(data, dtype="<i2", count=count * 6, offset=4).reshape(count, 6).astype(np.float32)
    samples = np.empty_like(raw)
    samples[:, :3] = raw[:, :3] * 0.001   # mg -> g
    samples[:, 3:] = raw[:, 3:] * 0.1     # 0.1 deg/s -> deg/s
    return seq, rate_hz, samples


def _audio_features(seg: np.ndarray):
    """Extract crisp transient & 8-band log-spectrum features from a ~240 ms 16 kHz mono PCM16 segment."""
    if len(seg) < 640:
        return dict(peak=0.0, rms=0.0, snr=0.0, crest=0.0, decay=1.0, hf_ratio=0.0, spec=np.zeros(8, np.float32))
    x = seg.astype(np.float32) / 32768.0
    x -= x.mean()

    # Frame RMS at 10 ms (160 samples), hop 5 ms (80 samples)
    hop = 80
    win = 160
    n_frames = max(1, (len(x) - win) // hop + 1)
    rms_arr = np.empty(n_frames, np.float32)
    for i in range(n_frames):
        f = x[i * hop : i * hop + win]
        rms_arr[i] = float(np.sqrt(np.mean(f * f)))

    pk_i = int(np.argmax(rms_arr))
    pk_rms = float(rms_arr[pk_i])
    pk_pos = pk_i * hop + win // 2

    # Peak amplitude near the max-RMS frame
    a0 = max(0, pk_pos - 120)
    a1 = min(len(x), pk_pos + 120)
    peak = float(np.max(np.abs(x[a0:a1]))) if a1 > a0 else 0.0

    # Baseline RMS before peak (or overall median if peak is near start)
    pre = rms_arr[: max(1, pk_i - 2)]
    base_rms = float(np.median(pre)) if len(pre) >= 3 else float(np.median(rms_arr))
    snr = pk_rms / max(base_rms, 0.0025)
    crest = peak / max(pk_rms, 1e-6)

    # Decay ratio: RMS at +30..+60 ms after peak vs peak RMS (clicks decay quickly; speech stays loud)
    post = rms_arr[min(n_frames - 1, pk_i + 6) : min(n_frames, pk_i + 13)]
    decay = float(np.mean(post)) / max(pk_rms, 1e-6) if len(post) else 1.0

    # 30 ms (480 samples) spectral slice around transient onset
    s0 = max(0, pk_pos - 80)
    s1 = min(len(x), s0 + 480)
    clip = x[s0:s1]
    if len(clip) < 480:
        clip = np.pad(clip, (0, 480 - len(clip)))
    mag2 = np.abs(np.fft.rfft(clip * np.hanning(480))) ** 2
    freqs = np.fft.rfftfreq(480, 1.0 / AUDIO_RATE)
    bands = np.zeros(8, np.float32)
    for b in range(8):
        m = (freqs >= BAND_EDGES_HZ[b]) & (freqs < BAND_EDGES_HZ[b + 1])
        bands[b] = float(np.sum(mag2[m]))
    tot = float(np.sum(bands)) + 1e-12
    hf_ratio = float(np.sum(bands[3:7])) / tot  # 1.5 - 7.0 kHz click band
    log_spec = np.log1p(bands / tot * 100.0)
    nrm = float(np.linalg.norm(log_spec))
    if nrm > 1e-6:
        log_spec = log_spec / nrm
    return dict(peak=peak, rms=pk_rms, snr=snr, crest=crest, decay=decay, hf_ratio=hf_ratio, spec=log_spec)


def feature_vector(imu_f: dict, aud_f: dict) -> np.ndarray:
    """14-dim fused feature vector (6 IMU + 8 audio/spectral summary) for calibration & classification."""
    spec = aud_f["spec"]
    return np.array([
        imu_f["peak_a_dyn"],
        imu_f["peak_jerk"],
        imu_f["peak_gyro"] / 100.0,
        imu_f["rot_angle"] / 90.0,
        imu_f["sharpness"],
        imu_f["pre_quiet_a"],
        min(aud_f["snr"], 15.0) / 5.0,
        min(aud_f["crest"], 8.0) / 4.0,
        min(aud_f["decay"], 2.0),
        aud_f["hf_ratio"],
        float(spec[2] + spec[3]),   # 0.8 - 2.5 kHz
        float(spec[4] + spec[5]),   # 2.5 - 5.5 kHz
        float(spec[6] + spec[7]),   # 5.5 - 8.0 kHz
        min(aud_f["peak"], 1.0),
    ], dtype=np.float32)


class FusionModel:
    """Lightweight numpy-only personalized classifier trained from 1-click web calibration."""

    def __init__(self, data=None):
        self.data = data or {}

    @classmethod
    def load(cls):
        if MODEL_PATH.exists():
            try:
                return cls(json.loads(MODEL_PATH.read_text(encoding="utf-8")))
            except Exception:
                pass
        return cls({})

    def save(self):
        MODEL_PATH.parent.mkdir(parents=True, exist_ok=True)
        tmp = MODEL_PATH.with_suffix(".tmp")
        tmp.write_text(json.dumps(self.data, indent=2), encoding="utf-8")
        tmp.replace(MODEL_PATH)

    def reset(self):
        self.data = {}
        if MODEL_PATH.exists():
            MODEL_PATH.unlink()

    @property
    def pos_count(self):
        return len(self.data.get("pos", []))

    @property
    def neg_count(self):
        return len(self.data.get("neg", []))

    @property
    def active(self):
        return self.pos_count >= 3

    def add_samples(self, label: str, vecs: list[list[float]]):
        assert label in ("pos", "neg")
        cur = self.data.get(label, [])
        cur.extend([[round(float(x), 4) for x in v] for v in vecs])
        self.data[label] = cur[-120:]  # keep latest 120 per class
        self._fit()
        self.save()

    def _fit(self):
        pos = np.array(self.data.get("pos", []), dtype=np.float64)
        neg = np.array(self.data.get("neg", []), dtype=np.float64)
        if len(pos) < 3:
            self.data.pop("weights", None)
            return

        if len(neg) >= 3:
            X = np.vstack([pos, neg])
            y = np.concatenate([np.ones(len(pos)), np.zeros(len(neg))])
            mu = X.mean(axis=0)
            sd = np.maximum(X.std(axis=0), 0.15)
            Xn = (X - mu) / sd
            # L2-regularized logistic regression via 120 gradient steps (pure numpy, deterministic)
            w = np.zeros(Xn.shape[1], dtype=np.float64)
            b = 0.0
            # Balance classes
            pw = np.where(y > 0.5, 0.5 / len(pos), 0.5 / len(neg))
            reg = 0.08
            lr = 0.8
            for _ in range(150):
                z = np.clip(Xn @ w + b, -20, 20)
                p = 1.0 / (1.0 + np.exp(-z))
                diff = (p - y) * pw
                w -= lr * (Xn.T @ diff + reg * w)
                b -= lr * float(np.sum(diff))
            self.data["weights"] = {
                "mode": "logreg",
                "mu": mu.round(5).tolist(),
                "sd": sd.round(5).tolist(),
                "w": w.round(5).tolist(),
                "b": round(float(b), 5),
                "threshold": 0.52,
            }
        else:
            # Positive-only prototype model: robust mean + diagonal scale (Mahalanobis-like distance)
            mu = np.median(pos, axis=0)
            sd = np.maximum(np.std(pos, axis=0), 0.28)
            dists = np.sqrt(np.mean(((pos - mu) / sd) ** 2, axis=1))
            max_d = float(np.percentile(dists, 90)) * 1.45 + 0.55
            self.data["weights"] = {
                "mode": "proto",
                "mu": mu.round(5).tolist(),
                "sd": sd.round(5).tolist(),
                "max_d": round(max(max_d, 1.55), 4),
            }

    def score(self, vec: np.ndarray):
        """Return (is_hit: bool, confidence: float) using calibrated model, or None if not calibrated."""
        w = self.data.get("weights")
        if not w:
            return None
        mu = np.array(w["mu"], dtype=np.float64)
        sd = np.array(w["sd"], dtype=np.float64)
        xn = (vec.astype(np.float64) - mu) / sd
        if w["mode"] == "logreg":
            z = float(np.clip(xn @ np.array(w["w"], dtype=np.float64) + w["b"], -20, 20))
            prob = 1.0 / (1.0 + math.exp(-z))
            return prob >= w["threshold"], round(prob, 3)
        else:
            d = float(np.sqrt(np.mean(xn * xn)))
            conf = max(0.0, min(1.0, 1.0 - d / (w["max_d"] * 1.5)))
            return d <= w["max_d"], round(conf, 3)


class FusionDetector:
    """Real-time 6-Axis IMU + 16 kHz Audio fusion detector for EDC fidget slides & spins."""

    def __init__(self, model: FusionModel | None = None):
        self.model = model if model is not None else FusionModel.load()
        # Rolling 3.0 s audio buffer of (arrival_t, pcm_chunk)
        self.audio_chunks = deque()
        self.audio_samples = 0
        self.audio_total_samples = 0
        self.audio_last_t = None

        # Rolling 1.2 s IMU buffer of (t, ax, ay, az, gx, gy, gz, a_mag, jerk, w_mag)
        self.imu_buf = deque(maxlen=400)   # 4 秒：走路检测要看最近 3 秒
        self.g_est = None
        self.prev_acc = None
        self.prev_gyro = None
        self.imu_packets = 0
        self.last_imu_t = None

        # Candidate queue waiting POST_WAIT_SEC for full post-window + audio alignment
        self.pending_cands = deque()
        self.last_cand_t = -10.0
        self.last_hit_t = -10.0
        self.recent_hits = deque(maxlen=8)
        self.rejected = {"walking": 0, "rhythm": 0}     # 被过滤掉的次数（调参看）

        # Live telemetry snapshot (for UI)
        self.live = {"imu_ok": False, "a_dyn": 0.0, "jerk": 0.0, "gyro": 0.0, "rate_hz": 0}

        # Calibration capture buffer: None or {"label": "pos"|"neg", "until": float, "vecs": []}
        self.calib = None

    def start_calibration(self, label: str, secs: float = 15.0, now: float | None = None):
        t = time.monotonic() if now is None else now
        self.calib = {"label": label, "until": t + secs, "vecs": [], "secs": secs}

    def check_calibration_done(self, now: float | None = None):
        """If calibration window finished, fit & save model and return summary dict; else None."""
        if not self.calib:
            return None
        t = time.monotonic() if now is None else now
        if t < self.calib["until"]:
            return None
        cal, self.calib = self.calib, None
        n = len(cal["vecs"])
        if n > 0:
            self.model.add_samples(cal["label"], cal["vecs"])
        return {
            "label": cal["label"],
            "captured": n,
            "pos_total": self.model.pos_count,
            "neg_total": self.model.neg_count,
            "active": self.model.active,
        }

    def feed_audio(self, pcm: np.ndarray, now: float | None = None):
        """Feed 16 kHz mono int16 PCM chunk into rolling audio ring buffer."""
        if len(pcm) == 0:
            return
        t = time.monotonic() if now is None else now
        chunk = np.asarray(pcm, dtype=np.int16)
        self.audio_chunks.append((t, chunk))
        self.audio_samples += len(chunk)
        self.audio_total_samples += len(chunk)
        self.audio_last_t = t
        # Trim buffer to last 3.2 seconds
        max_samples = int(AUDIO_RATE * 3.2)
        while self.audio_samples > max_samples and len(self.audio_chunks) > 1:
            _, old = self.audio_chunks.popleft()
            self.audio_samples -= len(old)

    def _slice_audio_around(self, t_center: float, half_win: float = 0.12) -> np.ndarray:
        """Extract PCM samples roughly spanning [t_center - half_win, t_center + half_win]."""
        if not self.audio_chunks or self.audio_last_t is None:
            return np.zeros(0, dtype=np.int16)
        # Concatenate recent buffer and index backward from audio_last_t
        all_pcm = np.concatenate([c for _, c in self.audio_chunks])
        total_dur = len(all_pcm) / AUDIO_RATE
        t_start = self.audio_last_t - total_dur
        i0 = int(round((t_center - half_win - t_start) * AUDIO_RATE))
        i1 = int(round((t_center + half_win - t_start) * AUDIO_RATE))
        i0 = max(0, min(len(all_pcm), i0))
        i1 = max(i0, min(len(all_pcm), i1))
        return all_pcm[i0:i1]

    def feed_imu(self, samples: np.ndarray, rate_hz: int = IMU_RATE, now: float | None = None):
        """Feed (N, 6) IMU batch [ax,ay,az (g), gx,gy,gz (deg/s)]. Returns list of confirmed hit dicts."""
        if samples is None or len(samples) == 0:
            return []
        t_end = time.monotonic() if now is None else now
        dt_s = 1.0 / max(1, rate_hz)
        n = len(samples)
        self.imu_packets += 1
        self.last_imu_t = t_end

        max_a, max_j, max_g = 0.0, 0.0, 0.0
        for i in range(n):
            t_i = t_end - (n - 1 - i) * dt_s
            acc = samples[i, :3]
            gyr = samples[i, 3:]
            if self.g_est is None:
                self.g_est = acc.copy()
                self.prev_acc = acc.copy()
                self.prev_gyro = gyr.copy()
            else:
                self.g_est = 0.92 * self.g_est + 0.08 * acc
            a_dyn = acc - self.g_est
            a_mag = float(np.linalg.norm(a_dyn))
            jerk = float(np.linalg.norm(acc - self.prev_acc))
            w_mag = float(np.linalg.norm(gyr))
            self.prev_acc = acc.copy()
            self.prev_gyro = gyr.copy()

            self.imu_buf.append((t_i, float(acc[0]), float(acc[1]), float(acc[2]),
                                 float(gyr[0]), float(gyr[1]), float(gyr[2]), a_mag, jerk, w_mag))
            if a_mag > max_a:
                max_a = a_mag
            if jerk > max_j:
                max_j = jerk
            if w_mag > max_g:
                max_g = w_mag

            # Trigger IMU candidate when either crisp shock OR deliberate rotary flick starts
            # (Typing/talking while worn has jerk < 0.05 g and gyro < 15 deg/s -> zero candidates!)
            if (jerk >= 0.22 or w_mag >= 95.0) and (t_i - self.last_cand_t >= 0.16):
                self.pending_cands.append(t_i)
                self.last_cand_t = t_i

        self.live = {
            "imu_ok": True,
            "a_dyn": round(max_a, 2),
            "jerk": round(max_j, 2),
            "gyro": round(max_g, 1),
            "rate_hz": int(rate_hz),
        }
        return self._evaluate_ready(t_end)

    def walking(self, t_evt: float) -> bool:
        """最近 3 秒的加速度有没有步伐那样的规律周期（每步 0.35–0.7 秒）。
        2026-12-11：一段会话 20 分钟里每分钟 68 次、间隔中位 0.50 秒——那是走路，不是推牌。"""
        a = np.array([r[7] for r in self.imu_buf if t_evt - 3.0 <= r[0] <= t_evt], dtype=np.float32)
        if len(a) < 200 or float(a.std()) < 0.04:          # 不到 2 秒，或者几乎没动
            return False
        a = a - a.mean()
        ac = np.correlate(a, a, mode="full")[len(a) - 1:]
        ac = ac / max(float(ac[0]), 1e-9)
        lo, hi = int(0.35 * IMU_RATE), int(0.70 * IMU_RATE)
        return float(ac[lo:hi + 1].max()) >= 0.45

    def rhythmic(self, t_evt: float) -> bool:
        """最近 4 次以上计数的间隔几乎一样（变化 < 15%），像步伐的节奏。"""
        ts = list(self.recent_hits) + [t_evt]
        if len(ts) < 5:
            return False
        gaps = np.diff(ts[-5:])
        return bool(gaps.mean() < 1.0 and gaps.std() / max(gaps.mean(), 1e-6) < 0.15)

    def _imu_window_features(self, t_evt: float):
        arr = [r for r in self.imu_buf if (t_evt - 0.08) <= r[0] <= (t_evt + 0.14)]
        pre = [r[7] for r in self.imu_buf if (t_evt - 0.30) <= r[0] < (t_evt - 0.08)]
        if len(arr) < 5:
            return None
        a_mags = np.array([r[7] for r in arr], dtype=np.float32)
        jerks = np.array([r[8] for r in arr], dtype=np.float32)
        gyros = np.array([r[9] for r in arr], dtype=np.float32)
        peak_a = float(np.max(a_mags))
        mean_a = float(np.mean(a_mags)) + 1e-4
        peak_j = float(np.max(jerks))
        peak_g = float(np.max(gyros))
        # Integrated angular travel in degrees over the 220 ms window
        rot_angle = float(np.sum(gyros)) * IMU_DT
        sharpness = peak_a / mean_a
        pre_quiet = float(np.median(pre)) if pre else 0.0
        return dict(
            peak_a_dyn=peak_a,
            peak_jerk=peak_j,
            peak_gyro=peak_g,
            rot_angle=rot_angle,
            sharpness=sharpness,
            pre_quiet_a=pre_quiet,
        )

    def _classify(self, imu_f: dict, aud_f: dict, vec: np.ndarray):
        """Return (kind, confidence) or (None, 0.0) if rejected."""
        # Reject extreme drop / heavy slam (> 6.5 g)
        if imu_f["peak_a_dyn"] > 6.5:
            return None, 0.0

        # Determine physical action flavor for display
        # 2026-12-11 收紧：原来 130°/s、35° 时，手臂摆动、转身、拿手机都算旋牌（一天 1262 次）
        is_spin = imu_f["peak_gyro"] >= 200.0 and imu_f["rot_angle"] >= 90.0
        has_crisp_audio = (
            aud_f["snr"] >= 2.2
            and aud_f["peak"] >= 0.035
            and aud_f["decay"] <= 0.68
            and aud_f["hf_ratio"] >= 0.16
        )

        # If user calibrated a personal model, let it decide (still gated by IMU candidate!)
        if self.model.active:
            ok, conf = self.model.score(vec)
            if not ok:
                return None, conf
            kind = "spin" if is_spin else ("slide" if has_crisp_audio else "slide_quiet")
            return kind, conf

        # Out-of-the-box physics fusion rules:
        # 1) Spin / 360-deg pivot (works even when 100% silent with PTFE!)
        if is_spin and imu_f["pre_quiet_a"] < 0.25:
            return "spin", round(min(0.98, 0.65 + imu_f["rot_angle"] / 250.0), 3)

        # 2) Slide + crisp acoustic snap (strongest multimodal fusion!)
        if imu_f["peak_jerk"] >= 0.32 and imu_f["sharpness"] >= 1.75 and has_crisp_audio:
            conf = min(0.99, 0.65 + 0.15 * min(imu_f["peak_jerk"], 1.5) + 0.05 * min(aud_f["snr"], 4.0))
            return "slide", round(conf, 3)

        # 3) Quiet magnetic snap (smooth PTFE slide with minimal audio, crisp localized shock)
        if (imu_f["peak_jerk"] >= 0.55 and imu_f["peak_a_dyn"] >= 0.42
                and imu_f["sharpness"] >= 2.20 and imu_f["pre_quiet_a"] < 0.35):
            return "slide_quiet", round(min(0.92, 0.58 + 0.20 * min(imu_f["peak_jerk"], 1.5)), 3)

        return None, 0.0

    def _evaluate_ready(self, now: float):
        hits = []
        while self.pending_cands and (now - self.pending_cands[0]) >= POST_WAIT_SEC:
            t_evt = self.pending_cands.popleft()
            imu_f = self._imu_window_features(t_evt)
            if imu_f is None:
                continue
            seg = self._slice_audio_around(t_evt, half_win=0.12)
            aud_f = _audio_features(seg)
            vec = feature_vector(imu_f, aud_f)

            # During active calibration window, collect candidates instead of counting
            if self.calib and now <= self.calib["until"]:
                # Require minimum physical movement so noise doesn't pollute positive capture
                if imu_f["peak_jerk"] >= 0.24 or imu_f["peak_gyro"] >= 100.0:
                    if t_evt - self.last_hit_t >= REARM_SEC:
                        self.calib["vecs"].append(vec.tolist())
                        self.last_hit_t = t_evt
                continue

            kind, conf = self._classify(imu_f, aud_f, vec)
            if kind is not None and self.walking(t_evt):
                self.rejected["walking"] += 1
                continue
            if kind is not None and self.rhythmic(t_evt):
                self.rejected["rhythm"] += 1
                self.recent_hits.append(t_evt)
                continue
            if kind is not None and (t_evt - self.last_hit_t) >= REARM_SEC:
                self.recent_hits.append(t_evt)
                self.last_hit_t = t_evt
                # Map event time to approximate audio sample offset in session
                lag = max(0.0, (self.audio_last_t - t_evt)) if self.audio_last_t is not None else 0.0
                sample = max(0, self.audio_total_samples - int(round(lag * AUDIO_RATE)))
                hits.append({
                    "sample": sample,
                    "kind": kind,
                    "conf": conf,
                    "jerk": round(imu_f["peak_jerk"], 2),
                    "gyro": round(imu_f["peak_gyro"], 1),
                    "snr": round(aud_f["snr"], 2),
                })
        return hits


# ============================================================
# SQLITE HISTORY STORAGE (compatible with existing DB + new `kind` column)
# ============================================================
def connect():
    DB.parent.mkdir(exist_ok=True)
    db = sqlite3.connect(DB)
    db.execute(
        "CREATE TABLE IF NOT EXISTS hits ("
        "session TEXT, sample INTEGER, day TEXT, kind TEXT DEFAULT 'slide', "
        "PRIMARY KEY(session, sample))"
    )
    cols = {r[1] for r in db.execute("PRAGMA table_info(hits)").fetchall()}
    if "kind" not in cols:
        db.execute("ALTER TABLE hits ADD COLUMN kind TEXT DEFAULT 'legacy'")
    return db


def save(events, replace=None):
    """Save list of (session, sample, day[, kind]) tuples."""
    if not events and replace is None:
        return
    norm = [e if len(e) == 4 else (*e, "slide") for e in events]
    db = connect()
    try:
        with db:
            if replace:
                db.execute("DELETE FROM hits WHERE session=?", (replace,))
            db.executemany("INSERT OR IGNORE INTO hits (session, sample, day, kind) VALUES (?,?,?,?)", norm)
    finally:
        db.close()


GROUPED = """
    SELECT session, sample, day, COALESCE(kind, 'legacy') AS kind,
           lag(sample) OVER (PARTITION BY session ORDER BY sample) AS previous
    FROM hits
"""


def days():
    """Return {day: total_count} for fusion hits (excludes noisy pre-fusion 'legacy' rows)."""
    db = connect()
    try:
        rows = db.execute(
            f"SELECT day, count(*) FROM ({GROUPED}) "
            "WHERE kind != 'legacy' AND (previous IS NULL OR sample - previous >= ?) "
            "GROUP BY day ORDER BY day DESC",
            (REARM_SAMPLES,),
        ).fetchall()
        return dict(rows)
    finally:
        db.close()


def today_breakdown():
    """Return detailed today counts by kind: {'total', 'slide', 'spin', 'slide_quiet'}."""
    today = dt.date.today().isoformat()
    db = connect()
    try:
        rows = db.execute(
            f"SELECT kind, count(*) FROM ({GROUPED}) "
            "WHERE day = ? AND kind != 'legacy' AND (previous IS NULL OR sample - previous >= ?) "
            "GROUP BY kind",
            (today, REARM_SAMPLES),
        ).fetchall()
        out = {"total": 0, "slide": 0, "spin": 0, "slide_quiet": 0}
        for k, c in rows:
            out[k] = out.get(k, 0) + c
            out["total"] += c
        return out
    finally:
        db.close()


def offsets(session):
    db = connect()
    try:
        return [
            sample / AUDIO_RATE
            for sample, in db.execute(
                f"SELECT sample FROM ({GROUPED} WHERE session=?) "
                "WHERE kind != 'legacy' AND (previous IS NULL OR sample - previous >= ?) ORDER BY sample",
                (session, REARM_SAMPLES),
            )
        ]
    finally:
        db.close()
