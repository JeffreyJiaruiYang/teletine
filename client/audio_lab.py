"""Teletine TB1 paired recordings. python client/audio_lab.py --pull
No uploads. Each timestamped folder contains a spoken label and two quiet WAVs.
"""
import argparse
import csv
import html
import json
from pathlib import Path
import subprocess
import sys
import time
import shutil
import contextlib
import io
import numpy as np
from scipy.io import wavfile
from scipy import signal

ROOT = Path(__file__).resolve().parent / 'recordings' / 'audio_lab'
REMOTE = '/sdcard/Android/data/com.coilfish.otolith_ring/files/audio_lab'


def db(x):
    return 20 * np.log10(np.maximum(x, 1e-9))


def measure(path, plots=None):
    rate, x = wavfile.read(path)
    if rate != 16000 or x.ndim != 1 or x.dtype != np.int16 or len(x) < rate:
        raise ValueError('expected mono 16 kHz PCM16')
    x = x.astype(float) / 32768
    f = np.fft.rfftfreq(len(x), 1 / rate)
    y = np.fft.irfft(np.fft.rfft(x) * ((f >= 1200) & (f <= 6500)), n=len(x))
    # Omit 200 ms around both edges, including any queued frames from previous mode.
    y = y[3200:-3200]
    rms = np.sqrt(np.mean(y[:len(y)//80*80].reshape(-1, 80)**2, axis=1))
    med, p95, p99 = db(np.percentile(rms, [50, 95, 99]))
    env = db(np.sqrt(np.mean(y[:len(y)//16*16].reshape(-1, 16)**2, axis=1)))
    # Period of the envelope, not a measurement of negotiated BLE interval.
    z = np.clip(env - np.median(env), -12, 18)
    z -= z.mean()
    ac = signal.correlate(z, z, mode='full', method='fft')[len(z)-1:]
    ac /= max(float(ac[0]), 1e-9)
    lag = int(np.argmax(ac[15:151]) + 15)
    # Per-100ms maximum 5ms energy; ratio between quiet and loud pulse windows.
    peaks = db(rms[:len(rms)//20*20].reshape(-1, 20).max(axis=1))
    if plots is not None:
        plots.append(peaks)
    spread = np.diff(np.percentile(peaks, [10, 90]))[0]
    return dict(seconds=len(x)/rate, median_db=med, p95_db=p95, p99_db=p99,
                contrast_db=p95-med, peak_spread_db=spread, lag_ms=lag,
                ac_peak=ac[lag], ac30=ac[30], ac45=ac[45], ac100=ac[100],
                clip_count=int((np.abs(x) >= .999).sum()))


def chart(levels):
    def y(v):
        return 8 + (np.clip(-v, 20, 90)-20)*2
    grid = ''.join(f'<path d="M40 {y(-v)}H720" stroke="#deded5"/>'
                   f'<text x="4" y="{y(-v)+4}">−{v}</text>' for v in [30,50,70,90])
    points = ' '.join(f'{40+i*7},{y(v):.1f}' for i,v in enumerate(levels))
    return (f'<svg viewBox="0 0 730 164">{grid}<polyline points="{points}" '
            'fill="none" stroke="currentColor" stroke-width="2.5"/></svg>')


def analyze(root):
    rows = []
    pages = ['''<!doctype html><html lang="zh"><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<title>吊坠声音实验</title><style>
body{font:16px/1.65 system-ui;background:#f7f6ef;color:#213735;max-width:1160px;margin:auto;padding:24px}
section{display:grid;grid-template-columns:repeat(auto-fit,minmax(min(400px,100%),1fr));gap:16px}
article{padding:20px;background:white;border-radius:20px;color:#00685c}article:first-child{color:#9a5014}
svg,audio{width:100%}h3{margin:0}small{font-weight:400}strong{color:#a73518}
</style><h1>吊坠声音实验</h1>
<p>每点为 100 毫秒内最响的 5 毫秒，频段 1.2–6.5 kHz，纵轴 dBFS，越高越响。曲线包含环境声。
音频均为相同电平规则下的 Opus 解码结果，未经自动增益和降噪。请用同一个音量比较。</p>''']
    for file in sorted(root.glob('*/meta.json')):
        meta = json.loads(file.read_text(encoding='utf-8'))
        folder = file.parent.name
        if not folder.isdigit():
            continue
        label = (file.parent/'scene.txt')
        scene = label.read_text(encoding='utf-8').strip() if label.exists() else meta['scene']
        pages.append(f'<h2>{html.escape(scene)} <small> · {folder}</small></h2>'
                     f'<a href="{folder}/label.wav">听口述标签</a><section>')
        print(file.parent.name, scene)
        pair = {}
        for name in ('single', 'batch'):
            mode = meta[name]
            dt = mode['ms']/1000
            packets, bundles, frames, lost, bad, decoded, errors = mode['delta']
            plots = []
            r = measure(file.parent / (name+'.wav'), plots)
            flags = []
            if (name == 'single' and bundles) or (name == 'batch' and bundles < .5*packets):
                flags.append('mode')
            if abs(r['seconds']-dt) > .35 or dt < 8.8 or dt > 9.6:
                flags.append('timing')
            if lost or bad or errors or r['clip_count']:
                flags.append('loss/clip')
            pair[name] = r
            title = '单帧' if name == 'single' else '合包'
            pages.append(f'<article><h3>{title} · P95 {r["p95_db"]:.1f} dBFS</h3>'
                         f'峰值波动 {r["peak_spread_db"]:.1f} dB · {packets/dt:.1f} 包/秒 · 丢包 {lost}'
                         f'<strong> {" ".join(flags)}</strong>{chart(plots[0])}'
                         f'<audio preload="none" controls src="{folder}/{name}.wav"></audio></article>')
            row = dict(session=file.parent.name, scene=scene, mode=name,
                       packets_s=packets/dt, bundles=bundles, frames_in_bundles=frames,
                       decoded_s=decoded/dt, lost=lost, malformed=bad, errors=errors,
                       **r, flags=','.join(flags))
            rows.append({k: round(float(v), 3) if isinstance(v, float) else v for k,v in row.items()})
            print(' ',name, 'p95 %.2f dBFS, contrast %.2f dB, swing %.2f dB, lag %d ms (r=%.2f), %.1f pkt/s' %
                  (r['p95_db'],r['contrast_db'],r['peak_spread_db'],r['lag_ms'],r['ac_peak'],packets/dt),*flags)
        diff = pair['batch']['p95_db']-pair['single']['p95_db']
        print('  batch minus single: %+.2f dB' % diff)
        pages.append(f'</section><p>合包相对单帧 P95 改变 {diff:+.2f} dB。负值表示减弱。</p>')
    if rows:
        (root/'report.html').write_text('\n'.join(pages)+'</html>', encoding='utf-8')
        with (root/'summary.csv').open('w',newline='',encoding='utf-8-sig') as out:
            writer=csv.DictWriter(out,fieldnames=rows[0])
            writer.writeheader()
            writer.writerows(rows)
    else:
        print('No complete sessions yet.')


def sync(adb, root):
    # Pull only committed experimental clips. Never enumerate daily recordings.
    root.mkdir(parents=True,exist_ok=True)
    result=subprocess.run(adb+['shell','ls',REMOTE],capture_output=True,text=True,timeout=12,check=True)
    added=[]
    for name in result.stdout.split():
        if not (name.isdigit() and len(name)==13):
            continue
        dest=root/name
        if (dest/'meta.json').exists():
            continue
        if subprocess.run(adb+['shell','test','-f',REMOTE+'/'+name+'/meta.json'],timeout=10).returncode:
            continue
        dest.mkdir(exist_ok=True)
        for f in ('label.wav','single.wav','batch.wav','meta.json'):
            tmp=dest/(f+'.part')
            subprocess.run(adb+['pull',REMOTE+'/'+name+'/'+f,str(tmp)],timeout=20,capture_output=True,check=True)
            if f=='meta.json':
                json.loads(tmp.read_text(encoding='utf-8'))
            else:
                wavfile.read(tmp)
            tmp.replace(dest/f)
        added.append(name)
    return added


if __name__ == '__main__':
    sys.stdout.reconfigure(encoding='utf-8')
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--pull',action='store_true')
    parser.add_argument('--watch',action='store_true',help='poll completed groups every 5 seconds until Ctrl+C')
    parser.add_argument('--adb',default=shutil.which('adb') or 'adb')
    parser.add_argument('--serial')
    parser.add_argument('--dir',type=Path,default=ROOT)
    args = parser.parse_args()
    adb=[args.adb]+(['-s',args.serial] if args.serial else [])
    if args.watch:
        print('Watching audio_lab only. Ctrl+C to stop.',flush=True)
        try:
            while not (args.dir/'STOP').exists():
                try:
                    added=sync(adb,args.dir)
                    if added or not (args.dir/'summary.csv').exists():
                        log=io.StringIO()
                        with contextlib.redirect_stdout(log):
                            analyze(args.dir)
                        print('\n'.join(log.getvalue().splitlines()[-4*max(1,len(added)):]),flush=True)
                except (subprocess.SubprocessError,OSError,ValueError) as e:
                    print('Waiting for device or complete files:',type(e).__name__,flush=True)
                time.sleep(5)
        except KeyboardInterrupt:
            pass
    else:
        if args.pull:
            sync(adb,args.dir)
        analyze(args.dir)

