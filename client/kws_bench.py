"""唤醒词测试：用 sherpa-onnx 的中文关键词识别模型（wenetspeech 3.3M）在已有录音里找候选唤醒词，
看「该认的认不认得出」「不该认的会不会乱触发」。只在本机跑，不改任何数据。

用法：.venv/Scripts/python kws_bench.py [录音1.wav ...]
默认测 recordings/ 下所有 wav。"""
import sys
import wave
from pathlib import Path

import numpy as np
import sherpa_onnx

sys.stdout.reconfigure(encoding='utf-8')
HERE = Path(__file__).resolve().parent
M = HERE / 'models' / 'sherpa-onnx-kws-zipformer-wenetspeech-3.3M-2024-01-01'

CANDIDATES = ['欧米欧米', '饼饼饼饼', '小麦小麦', '嘿饼饼', '记一下', '麦克脆片']
# 每个词一组参数：分数加成（越大越容易触发）和门槛（越小越容易触发），两档对比
SETTINGS = [('默认', 1.0, 0.25), ('宽松', 2.0, 0.15)]


def tokens_for(words):
    lines = sherpa_onnx.text2token(words, tokens=str(M / 'tokens.txt'), tokens_type='ppinyin')
    return [' '.join(t) for t in lines]


def spotter(keywords_file, score, thr):
    return sherpa_onnx.KeywordSpotter(
        tokens=str(M / 'tokens.txt'),
        encoder=str(M / 'encoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx'),
        decoder=str(M / 'decoder-epoch-12-avg-2-chunk-16-left-64.int8.onnx'),
        joiner=str(M / 'joiner-epoch-12-avg-2-chunk-16-left-64.int8.onnx'),
        keywords_file=str(keywords_file),
        keywords_score=score,
        keywords_threshold=thr,
        num_threads=2,
        provider='cpu',
    )


def read(path):
    with wave.open(str(path)) as w:
        sr = w.getframerate()
        x = np.frombuffer(w.readframes(w.getnframes()), dtype=np.int16).astype(np.float32) / 32768
    return sr, x


def run(kws, sr, x):
    hits = []
    s = kws.create_stream()
    step = int(0.1 * sr)
    for i in range(0, len(x), step):
        s.accept_waveform(sr, x[i:i + step])
        while kws.is_ready(s):
            kws.decode_stream(s)
            r = kws.get_result(s)
            if r:
                hits.append((round(i / sr, 1), r))
                kws.reset_stream(s)
    s.accept_waveform(sr, np.zeros(int(0.6 * sr), dtype=np.float32))
    s.input_finished()
    while kws.is_ready(s):
        kws.decode_stream(s)
        r = kws.get_result(s)
        if r:
            hits.append((round(len(x) / sr, 1), r))
            kws.reset_stream(s)
    return hits


def main():
    files = [Path(f) for f in sys.argv[1:]] or sorted((HERE / 'recordings').glob('*.wav'))
    toks = tokens_for(CANDIDATES)
    kw_file = HERE / 'data' / 'kws_keywords.txt'
    kw_file.parent.mkdir(exist_ok=True)
    kw_file.write_text('\n'.join(f'{t} @{w}' for t, w in zip(toks, CANDIDATES)) + '\n', encoding='utf-8')
    print('候选词的拼音：')
    for t, w in zip(toks, CANDIDATES):
        print(f'  {w}: {t}')
    total = sum(len(read(f)[1]) / read(f)[0] for f in files)
    print(f'\n录音 {len(files)} 段，共 {total / 60:.1f} 分钟\n')
    for label, score, thr in SETTINGS:
        kws = spotter(kw_file, score, thr)
        counts = {w: [] for w in CANDIDATES}
        for f in files:
            sr, x = read(f)
            if len(x) < sr:
                continue
            for t, w in run(kws, sr, x):
                counts.setdefault(w, []).append(f'{f.stem[-6:]}@{int(t // 60)}:{t % 60:04.1f}')
        print(f'【{label}】分数加成 {score}，门槛 {thr}')
        for w in CANDIDATES:
            print(f'  {w}: {len(counts[w])} 次  {" ".join(counts[w][:8])}')
        print()


if __name__ == '__main__':
    main()
