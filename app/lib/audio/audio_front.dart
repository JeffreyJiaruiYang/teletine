import 'dart:math' as math;
import 'dart:typed_data';

/// 2nd-order Butterworth 100 Hz high-pass filter (Direct Form II transposed),
/// identical to `client/audio_front.py` to remove clothing rub thumps.
class HighPassFilter {
  HighPassFilter({double fc = 100.0, double fs = 16000.0}) {
    final w = 2.0 * math.pi * fc / fs;
    final cosw = math.cos(w);
    final alpha = math.sin(w) / math.sqrt2;
    final a0 = 1.0 + alpha;
    _b0 = (1.0 + cosw) * 0.5 / a0;
    _b1 = -(1.0 + cosw) / a0;
    _b2 = (1.0 + cosw) * 0.5 / a0;
    _a1 = (-2.0 * cosw) / a0;
    _a2 = (1.0 - alpha) / a0;
  }

  late final double _b0, _b1, _b2, _a1, _a2;
  double _z1 = 0.0;
  double _z2 = 0.0;

  void reset() {
    _z1 = 0.0;
    _z2 = 0.0;
  }

  Float32List process(Float32List input) {
    final n = input.length;
    final out = Float32List(n);
    var z1 = _z1;
    var z2 = _z2;
    for (var i = 0; i < n; i++) {
      final v = input[i];
      final y = _b0 * v + z1;
      z1 = _b1 * v - _a1 * y + z2;
      z2 = _b2 * v - _a2 * y;
      out[i] = y;
    }
    _z1 = z1;
    _z2 = z2;
    return out;
  }
}

/// Smooth segment AGC (target peak 0.5, max 20x gain, linear ramp across frame),
/// identical to `client/audio_front.py`.
class SmoothAgc {
  static const double target = 0.5;
  static const double maxGain = 20.0;
  double _gain = 1.0;

  void reset() => _gain = 1.0;

  Float32List process(Float32List input) {
    final n = input.length;
    if (n == 0) return input;
    var peak = 0.0;
    for (var i = 0; i < n; i++) {
      final a = input[i].abs();
      if (a > peak) peak = a;
    }
    final nextGain =
        (target / math.max(peak, 1e-6)).clamp(1.0, maxGain).toDouble();
    final out = Float32List(n);
    final denom = n > 1 ? (n - 1).toDouble() : 1.0;
    for (var i = 0; i < n; i++) {
      final g = _gain + (nextGain - _gain) * (i / denom);
      out[i] = (input[i] * g).clamp(-1.0, 1.0).toDouble();
    }
    _gain = nextGain;
    return out;
  }
}

Float32List pcm16ToFloat32(Int16List pcm) {
  final n = pcm.length;
  final out = Float32List(n);
  const scale = 1.0 / 32768.0;
  for (var i = 0; i < n; i++) {
    out[i] = pcm[i] * scale;
  }
  return out;
}

double computeRms(Int16List pcm) {
  if (pcm.isEmpty) return 0.0;
  var sum = 0.0;
  for (var i = 0; i < pcm.length; i++) {
    final v = pcm[i] / 32768.0;
    sum += v * v;
  }
  return math.sqrt(sum / pcm.length);
}
