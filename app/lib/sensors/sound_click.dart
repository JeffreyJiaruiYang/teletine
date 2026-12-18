import 'dart:math' as math;
import 'dart:typed_data';

import 'slide_fusion.dart';

/// 只用麦克风数推牌（实验）：找「突然响起、很快衰减、偏高频」的咔哒声。
///
/// 默认计数方式。六轴关掉后吊坠省电，但这个方法会把敲桌子、拍手之类的
/// 短促声音也算进去；以后换霍尔传感器再做准确计数。
class SoundClickDetector {
  static const _frame = 160; // 10 ms @ 16 kHz
  static const _rearmFrames = 28; // 280 ms 内不重复计
  static const _tailFrames = 6; // 看峰值后 60 ms 衰减得快不快

  final _pending = <double>[]; // 不足一帧的样本
  double _baseline = 0.004;
  double _prevRms = 0;
  int _frameNo = 0;
  int _lastHit = -1000;

  // 正在观察的候选
  int? _candStart;
  double _candPeak = 0;
  double _candHf = 0;
  final _tail = <double>[];

  /// 喂 16 kHz 单声道 PCM，返回这段里识别到的推牌。
  List<SlideHit> feed(Int16List pcm) {
    final hits = <SlideHit>[];
    for (final s in pcm) {
      _pending.add(s / 32768.0);
      if (_pending.length == _frame) {
        final h = _onFrame(_pending);
        if (h != null) hits.add(h);
        _pending.clear();
      }
    }
    return hits;
  }

  SlideHit? _onFrame(List<double> x) {
    _frameNo++;
    var sum = 0.0, dsum = 0.0, mean = 0.0;
    for (final v in x) {
      mean += v;
    }
    mean /= x.length;
    var prev = x.first - mean;
    for (final raw in x) {
      final v = raw - mean;
      sum += v * v;
      final d = v - prev;
      dsum += d * d;
      prev = v;
    }
    final rms = math.sqrt(sum / x.length);
    // 一阶差分能量 / 原始能量：高频越多越大（白噪声约 1.4，浊音说话约 0.2～0.4）
    final hf = sum > 1e-12 ? math.sqrt(dsum / sum) : 0.0;

    SlideHit? hit;
    if (_candStart != null) {
      _tail.add(rms);
      if (rms > _candPeak) {
        _candPeak = rms;
        _candHf = hf;
      }
      if (_tail.length >= _tailFrames) {
        hit = _judge();
        _candStart = null;
        _tail.clear();
      }
    } else if (_frameNo - _lastHit >= _rearmFrames &&
        rms > math.max(6 * _baseline, 0.02) &&
        rms > 2.5 * _prevRms) {
      _candStart = _frameNo;
      _candPeak = rms;
      _candHf = hf;
    } else {
      // 只在安静帧上慢慢跟踪底噪
      _baseline = 0.98 * _baseline + 0.02 * math.max(rms, 0.001);
    }
    _prevRms = rms;
    return hit;
  }

  SlideHit? _judge() {
    // 峰值后 30～60 ms 的平均响度
    final late = _tail.skip(3).toList();
    final decay = late.isEmpty
        ? 1.0
        : late.reduce((a, b) => a + b) / late.length / _candPeak;
    final snr = _candPeak / math.max(_baseline, 0.0025);
    if (decay > 0.35 || _candHf < 0.7 || snr < 6) return null;
    _lastHit = _candStart!;
    final conf = (0.5 +
            0.2 * (1 - decay / 0.35) +
            0.15 * ((_candHf - 0.7) / 0.7).clamp(0.0, 1.0) +
            0.15 * ((snr - 6) / 14).clamp(0.0, 1.0))
        .clamp(0.0, 0.99);
    return SlideHit(kind: 'slide', conf: conf, jerk: 0, gyro: 0, snr: snr);
  }
}
