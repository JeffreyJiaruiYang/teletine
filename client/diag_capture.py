"""Automated pure-battery bit-exact raw PDM PCM diagnostic capture & analyzer (F1-F8).

Connects to the XIAO nRF52840 Sense running `omi_devkit1_diag_pcm.uf2` ("Omi Diag"),
downloads pre-captured offline buffers (F1: PDM-only, F2: PDM+Opus with BLE completely off),
then runs single-variable live BLE captures (F3-F8) with bit-exact FNV-1a checksums,
saves 16 kHz 16-bit WAV files, and prints a full quantitative forensics report.
"""
import asyncio
import datetime as dt
import json
import struct
import wave
from pathlib import Path

import av
import numpy as np
from bleak import BleakClient, BleakScanner

AUDIO_DATA = "19b10001-e8f2-537e-4f6c-d104768a1214"
DIAG_INFO  = "44494147-0001-1000-8000-00805f9b34fb"
DIAG_CMD   = "44494147-0002-1000-8000-00805f9b34fb"
DIAG_DATA  = "44494147-0003-1000-8000-00805f9b34fb"

RATE = 16000
INFO_FMT = "<HBBHHHHBBBBbBI"  # 22 bytes packed struct diag_info_pkt


def fnv1a_32(data: bytes) -> int:
    h = 2166136261
    for b in data:
        h ^= b
        h = (h * 16777619) & 0xFFFFFFFF
    return h


def parse_info(raw: bytes) -> dict:
    vals = struct.unpack(INFO_FMT, raw[:struct.calcsize(INFO_FMT)])
    phy_map = {1: "1M", 2: "2M", 4: "Coded"}
    return {
        "conn_interval_raw": vals[0],
        "conn_interval_ms": round(vals[0] * 1.25, 2),
        "tx_phy": phy_map.get(vals[1], str(vals[1])),
        "rx_phy": phy_map.get(vals[2], str(vals[2])),
        "tx_max_len": vals[3],
        "rx_max_len": vals[4],
        "att_mtu": vals[5],
        "mic_buf_samples": vals[6],
        "mic_buf_ms": round(vals[6] / 16.0, 1),
        "dcdc_en": vals[7],
        "dcdc_hv_en": vals[8],
        "mic_h0h1": vals[9],
        "capture_active": vals[10],
        "tx_power_dbm": vals[11],
        "tx_power_err": vals[12],
        "diag_samples": vals[13],
    }


def save_wav(path: Path, samples: np.ndarray):
    with wave.open(str(path), "wb") as wf:
        wf.setnchannels(1)
        wf.setsampwidth(2)
        wf.setframerate(RATE)
        wf.writeframes(samples.astype("<i2").tobytes())


class OpusFrameDecoder:
    def __init__(self):
        self.ctx = av.CodecContext.create("opus", "r")
        self.ctx.sample_rate = RATE
        self.ctx.layout = "mono"
        self.rs = av.AudioResampler(format="s16", layout="mono", rate=RATE)
        self.frag_buf = bytearray()
        self.expected_frag = 0
        self.pcm_chunks = []
        self.packet_count = 0
        self.frame_sizes = []

    def feed_ble(self, data: bytes):
        if len(data) < 3:
            return
        frag = data[2]
        payload = data[3:]
        if frag == 0:
            if self.frag_buf:
                self._decode_frame(bytes(self.frag_buf))
            self.frag_buf = bytearray(payload)
            self.expected_frag = 1
        elif frag == self.expected_frag:
            self.frag_buf.extend(payload)
            self.expected_frag += 1
        else:
            self.frag_buf.clear()
            self.expected_frag = 0
        self.packet_count += 1

    def _decode_frame(self, frame: bytes):
        self.frame_sizes.append(len(frame))
        try:
            for f in self.ctx.decode(av.Packet(frame)):
                for g in self.rs.resample(f):
                    self.pcm_chunks.append(g.to_ndarray().reshape(-1).astype(np.int16))
        except Exception:
            pass

    def flush(self) -> np.ndarray:
        if self.frag_buf:
            self._decode_frame(bytes(self.frag_buf))
            self.frag_buf.clear()
        return np.concatenate(self.pcm_chunks) if self.pcm_chunks else np.zeros(0, np.int16)


def analyze_wav(name: str, samples: np.ndarray) -> dict:
    x = samples.astype(np.float64) / 32768.0
    # Remove DC offset
    x = x - np.mean(x)
    full_rms = float(np.sqrt(np.mean(x * x)))
    full_dbfs = 20.0 * np.log10(full_rms + 1e-12)

    # 1.2 - 6.5 kHz click band
    X = np.fft.rfft(x)
    freqs = np.fft.rfftfreq(len(x), 1.0 / RATE)
    X_bp = X.copy()
    X_bp[(freqs < 1200) | (freqs > 6500)] = 0
    y = np.fft.irfft(X_bp, n=len(x))

    # 5ms block RMS in 1.2-6.5 kHz band
    n5 = (len(y) // 80) * 80
    b5 = np.sqrt(np.mean(y[:n5].reshape(-1, 80) ** 2, axis=1))
    bp_med = float(np.median(b5))
    bp_p95 = float(np.percentile(b5, 95))
    bp_max = float(np.max(b5))
    crest = bp_max / (bp_med + 1e-12)
    bp_p95_dbfs = 20.0 * np.log10(bp_p95 + 1e-12)

    # 1ms envelope modulation FFT (5..120 Hz)
    n1 = (len(y) // 16) * 16
    env = np.sqrt(np.mean(y[:n1].reshape(-1, 16) ** 2, axis=1))
    env = env - np.mean(env)
    E = np.abs(np.fft.rfft(env * np.hanning(len(env))))
    ef = np.fft.rfftfreq(len(env), 1.0 / 1000.0)
    idx_e = np.where((ef >= 5.0) & (ef <= 120.0))[0]
    top_e = idx_e[np.argsort(E[idx_e])[::-1][:4]]
    mod_peaks = [{"hz": round(float(ef[k]), 2), "ms": round(1000.0 / float(ef[k]), 1), "amp": round(float(E[k]), 5)} for k in top_e]

    # High-frequency carrier peaks (> 800 Hz)
    F = np.abs(np.fft.rfft(x * np.hanning(len(x)))) / len(x) * 2.0
    idx_f = np.where(freqs > 800.0)[0]
    top_f = idx_f[np.argsort(F[idx_f])[::-1][:5]]
    carrier_peaks = [{"hz": round(float(freqs[k]), 1), "amp": round(float(F[k]), 6)} for k in top_f]

    return {
        "name": name,
        "samples": int(len(samples)),
        "duration_s": round(len(samples) / RATE, 3),
        "full_rms": round(full_rms, 6),
        "full_dbfs": round(full_dbfs, 2),
        "bp_med": round(bp_med, 6),
        "bp_p95": round(bp_p95, 6),
        "bp_max": round(bp_max, 6),
        "bp_p95_dbfs": round(bp_p95_dbfs, 2),
        "crest_max_med": round(crest, 2),
        "mod_peaks": mod_peaks,
        "carrier_peaks": carrier_peaks,
    }


async def run_experiment():
    ts = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    out_dir = Path(__file__).resolve().parent / "recordings" / f"diag_{ts}"
    out_dir.mkdir(parents=True, exist_ok=True)

    print("Scanning for 'Omi Diag' (make sure pendant booted on PURE BATTERY and blinked green)...")
    dev = await BleakScanner.find_device_by_filter(
        lambda d, adv: d.name and "Omi Diag" in d.name,
        timeout=20.0,
    )
    if not dev:
        raise RuntimeError("Could not find 'Omi Diag' over BLE!")
    print(f"Found {dev.name} [{dev.address}]")

    async with BleakClient(dev, timeout=20.0) as client:
        await asyncio.sleep(1.0)  # allow PHY/DLE/MTU negotiation to settle

        info0 = parse_info(await client.read_gatt_char(DIAG_INFO))
        expected_bytes = info0["diag_samples"] * 2
        print("Initial BLE link info:", json.dumps(info0))

        # Setup raw PCM dump receiver
        dump_buf = bytearray(expected_bytes)
        dump_received = 0
        dump_eof = asyncio.Event()
        dump_meta = {}

        def on_diag_data(_sender, data: bytearray):
            nonlocal dump_received
            if len(data) < 4:
                return
            off = struct.unpack_from("<I", data, 0)[0]
            if off == 0xFFFFFFFF:
                if len(data) >= 12:
                    crc, total = struct.unpack_from("<II", data, 4)
                    dump_meta["crc"] = crc
                    dump_meta["total"] = total
                dump_eof.set()
                return
            payload = data[4:]
            end = min(off + len(payload), expected_bytes)
            n = end - off
            if n > 0:
                dump_buf[off:end] = payload[:n]
                dump_received += n

        await client.start_notify(DIAG_DATA, on_diag_data)

        async def dump_slot(cmd_byte: int, label: str) -> np.ndarray:
            nonlocal dump_received
            dump_buf[:] = b"\x00" * expected_bytes
            dump_received = 0
            dump_meta.clear()
            dump_eof.clear()
            await client.write_gatt_char(DIAG_CMD, bytes([cmd_byte]), response=False)
            await asyncio.wait_for(dump_eof.wait(), timeout=20.0)
            calc_crc = fnv1a_32(bytes(dump_buf))
            ok = (calc_crc == dump_meta.get("crc")) and (dump_received == expected_bytes)
            print(f"  [{label}] downloaded {dump_received}/{expected_bytes} bytes, crc_ok={ok}")
            if not ok:
                print(f"    WARNING: calc_crc={calc_crc:#x}, fw_crc={dump_meta.get('crc', 0):#x}")
            return np.frombuffer(bytes(dump_buf), dtype="<i2").copy()

        async def send_cmd(cmd_byte: int):
            await client.write_gatt_char(DIAG_CMD, bytes([cmd_byte]), response=False)
            await asyncio.sleep(0.25)

        async def capture_live(label: str, save_opus: bool = False):
            dec = OpusFrameDecoder() if save_opus else None
            audio_pkts = 0

            def on_audio(_sender, data: bytearray):
                nonlocal audio_pkts
                audio_pkts += 1
                if dec is not None:
                    dec.feed_ble(bytes(data))

            await client.start_notify(AUDIO_DATA, on_audio)
            await asyncio.sleep(0.8)  # let live BLE Opus stream reach steady state
            info = parse_info(await client.read_gatt_char(DIAG_INFO))
            await client.write_gatt_char(DIAG_CMD, bytes([0x03]), response=False)
            # Poll until 1.50s capture completes
            await asyncio.sleep(1.7)
            for _ in range(30):
                st = parse_info(await client.read_gatt_char(DIAG_INFO))
                if st["capture_active"] == 0:
                    break
                await asyncio.sleep(0.1)
            await client.stop_notify(AUDIO_DATA)
            await asyncio.sleep(0.2)
            raw_pcm = await dump_slot(0x01, label)
            opus_pcm = dec.flush() if dec is not None else None
            extra = {
                "ble_audio_pkts": audio_pkts,
                "opus_frame_avg_bytes": round(float(np.mean(dec.frame_sizes)), 1) if (dec and dec.frame_sizes) else None,
                "info": info,
            }
            return raw_pcm, opus_pcm, extra

        results = []

        # F1 & F2: Pre-captured at boot BEFORE bt_enable()!
        print("\n--- Dumping offline pre-BLE captures (F1, F2) ---")
        f1 = await dump_slot(0x01, "F1_pdm_only")
        save_wav(out_dir / "F1_pdm_only.wav", f1)
        results.append(analyze_wav("F1_pdm_only (PDM=1, Opus=0, BLE=0)", f1))

        f2 = await dump_slot(0x02, "F2_pdm_opus_noble")
        save_wav(out_dir / "F2_pdm_opus_noble.wav", f2)
        results.append(analyze_wav("F2_pdm_opus_noble (PDM=1, Opus=1, BLE=0)", f2))

        # F3: Baseline BLE 0 dBm + DCDC ON + S0S1 + 100ms (raw + Opus decoded)
        print("\n--- Capturing F3: BLE 0 dBm + DCDC + S0S1 + 100ms ---")
        f3_raw, f3_opus, f3_meta = await capture_live("F3_ble_0dbm_dcdc_s0s1_100ms_raw", save_opus=True)
        save_wav(out_dir / "F3_ble_0dbm_dcdc_s0s1_100ms_raw.wav", f3_raw)
        save_wav(out_dir / "F3_ble_0dbm_dcdc_s0s1_100ms_opus.wav", f3_opus)
        r3 = analyze_wav("F3_ble_0dbm_dcdc_s0s1_100ms_raw", f3_raw)
        r3["meta"] = f3_meta
        results.append(r3)
        results.append(analyze_wav("F3_ble_0dbm_dcdc_s0s1_100ms_opus", f3_opus))

        # F4: Single-var LDO (DCDC OFF)
        print("\n--- Capturing F4: BLE 0 dBm + PURE LDO (DCDC OFF) + S0S1 + 100ms ---")
        await send_cmd(0x10)
        f4_raw, _, f4_meta = await capture_live("F4_ble_0dbm_ldo_s0s1_100ms_raw")
        await send_cmd(0x11)  # restore DCDC ON
        save_wav(out_dir / "F4_ble_0dbm_ldo_s0s1_100ms_raw.wav", f4_raw)
        r4 = analyze_wav("F4_ble_0dbm_ldo_s0s1_100ms_raw", f4_raw)
        r4["meta"] = f4_meta
        results.append(r4)

        # F5: Single-var P1.10 High-Drive H0H1
        print("\n--- Capturing F5: BLE 0 dBm + DCDC + P1.10 H0H1 + 100ms ---")
        await send_cmd(0x12)
        f5_raw, _, f5_meta = await capture_live("F5_ble_0dbm_dcdc_h0h1_100ms_raw")
        await send_cmd(0x13)  # restore S0S1
        save_wav(out_dir / "F5_ble_0dbm_dcdc_h0h1_100ms_raw.wav", f5_raw)
        r5 = analyze_wav("F5_ble_0dbm_dcdc_h0h1_100ms_raw", f5_raw)
        r5["meta"] = f5_meta
        results.append(r5)

        # F6: Single-var 20ms buffer (exact D version!)
        print("\n--- Capturing F6: BLE 0 dBm + DCDC + S0S1 + 20ms buffer (D var) ---")
        await send_cmd(0x21)
        f6_raw, _, f6_meta = await capture_live("F6_ble_0dbm_dcdc_s0s1_20ms_raw")
        await send_cmd(0x20)  # restore 100ms
        save_wav(out_dir / "F6_ble_0dbm_dcdc_s0s1_20ms_raw.wav", f6_raw)
        r6 = analyze_wav("F6_ble_0dbm_dcdc_s0s1_20ms_raw", f6_raw)
        r6["meta"] = f6_meta
        results.append(r6)

        # F7: Single-var +8 dBm TX power
        print("\n--- Capturing F7: BLE +8 dBm + DCDC + S0S1 + 100ms ---")
        await send_cmd(0x30)
        f7_raw, _, f7_meta = await capture_live("F7_ble_p8dbm_dcdc_s0s1_100ms_raw")
        save_wav(out_dir / "F7_ble_p8dbm_dcdc_s0s1_100ms_raw.wav", f7_raw)
        r7 = analyze_wav("F7_ble_p8dbm_dcdc_s0s1_100ms_raw", f7_raw)
        r7["meta"] = f7_meta
        results.append(r7)

        # F8: Single-var -8 dBm TX power
        print("\n--- Capturing F8: BLE -8 dBm + DCDC + S0S1 + 100ms ---")
        await send_cmd(0x32)
        f8_raw, _, f8_meta = await capture_live("F8_ble_m8dbm_dcdc_s0s1_100ms_raw")
        await send_cmd(0x31)  # restore 0 dBm
        save_wav(out_dir / "F8_ble_m8dbm_dcdc_s0s1_100ms_raw.wav", f8_raw)
        r8 = analyze_wav("F8_ble_m8dbm_dcdc_s0s1_100ms_raw", f8_raw)
        r8["meta"] = f8_meta
        results.append(r8)

        await client.stop_notify(DIAG_DATA)

    summary = {"timestamp": ts, "out_dir": str(out_dir), "ble_info": info0, "results": results}
    (out_dir / "results.json").write_text(json.dumps(summary, indent=2, ensure_ascii=False), encoding="utf-8")

    print("\n================ BIT-EXACT RAW PCM DIAGNOSTIC SUMMARY ================")
    print(f"BLE Link: interval={info0['conn_interval_ms']} ms, PHY={info0['tx_phy']}/{info0['rx_phy']}, "
          f"DLE={info0['tx_max_len']}/{info0['rx_max_len']}, MTU={info0['att_mtu']}")
    print(f"{'Condition':<42} | {'Full dBFS':>9} | {'BP med':>8} | {'BP p95':>8} | {'BP max':>8} | {'Crest':>5} | {'Top Mod Hz'}")
    print("-" * 112)
    for r in results:
        top_mod = f"{r['mod_peaks'][0]['hz']}Hz({r['mod_peaks'][0]['ms']}ms)" if r["mod_peaks"] else "-"
        print(f"{r['name']:<42} | {r['full_dbfs']:>9.2f} | {r['bp_med']:>8.5f} | {r['bp_p95']:>8.5f} | "
              f"{r['bp_max']:>8.5f} | {r['crest_max_med']:>5.1f} | {top_mod}")
    print(f"\nSaved all WAVs + results.json to: {out_dir}")


if __name__ == "__main__":
    asyncio.run(run_experiment())
