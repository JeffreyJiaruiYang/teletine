import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/sensors/sound_click.dart';

Int16List _silence(int ms, math.Random r) =>
    Int16List.fromList(List.generate(ms * 16, (_) => (r.nextDouble() - .5) * 60 ~/ 1));

/// 20 ms 指数衰减的白噪声爆裂，像磁吸卡片「咔哒」一声。
Int16List _click(math.Random r) => Int16List.fromList(List.generate(320, (i) {
      final env = math.exp(-i / 50.0);
      return ((r.nextDouble() * 2 - 1) * 20000 * env).round();
    }));

/// 持续 400 ms 的 200 Hz 浊音，模拟说话。
Int16List _voice() => Int16List.fromList(List.generate(6400, (i) {
      final env = math.min(1.0, i / 160.0);
      return (math.sin(2 * math.pi * 200 * i / 16000) * 9000 * env).round();
    }));

void main() {
  test('Counts sharp clicks, ignores sustained voice', () {
    final r = math.Random(7);
    final d = SoundClickDetector();
    var n = 0;
    n += d.feed(_silence(500, r)).length;
    for (var k = 0; k < 3; k++) {
      n += d.feed(_click(r)).length;
      n += d.feed(_silence(400, r)).length;
    }
    expect(n, 3);

    n = 0;
    for (var k = 0; k < 3; k++) {
      n += d.feed(_voice()).length;
      n += d.feed(_silence(300, r)).length;
    }
    expect(n, 0);
  });

  test('Two clicks closer than the re-arm window count once', () {
    final r = math.Random(3);
    final d = SoundClickDetector();
    var n = d.feed(_silence(500, r)).length;
    n += d.feed(_click(r)).length;
    n += d.feed(_silence(100, r)).length;
    n += d.feed(_click(r)).length;
    n += d.feed(_silence(400, r)).length;
    expect(n, 1);
  });
}
