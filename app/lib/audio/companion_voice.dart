import 'dart:math' as math;
import 'dart:typed_data';

import 'playback_denoiser.dart';

/// A wordless two- or three-syllable voice. No microphone, TTS or text input.
Uint8List companionVoice(String preset, {required bool question}) {
  const rate = 16000;
  final base =
      const {
        'wheat': 317,
        'taro': 365,
        'blueberry': 270,
        'bun': 290,
        'bingbing': 406,
      }[preset] ??
      317;
  final notes = question ? [1.0, .91, 1.19] : [1.14, .92];
  final samples = Float32List(question ? 6480 : 4640);
  var start = 0;
  for (int n = 0; n < notes.length; n++) {
    final last = n == notes.length - 1;
    final length = last
        ? 2390
        : n == 0
        ? 1660
        : 1340;
    final vowel = n == 0
        ? (550.0, 1550.0)
        : last
        ? (720.0, 1240.0)
        : (380.0, 2050.0);
    var phase = 0.0;
    for (int i = 0; i < length; i++) {
      final t = i / length;
      final f =
          base *
          notes[n] *
          (1 +
              .055 * math.sin(math.pi * t) +
              (last ? (question ? .12 : -.14) : -.05) * t);
      phase += 2 * math.pi * f / rate;
      final env = math.pow(math.sin(math.pi * t), 1.3);
      var value = 0.0;
      for (int k = 1; k <= 10; k++) {
        double peak(double center, double width) =>
            math.exp(-math.pow((f * k - center) / width, 2).toDouble());
        final weight =
            (.45 + 1.1 * peak(vowel.$1, 250) + .78 * peak(vowel.$2, 340)) / k;
        value += weight * math.sin(k * phase);
      }
      samples[start + i] = .15 * env * value;
    }
    start += length + 340;
  }
  return encodePcm16Wav(samples, sampleRate: rate);
}
