import 'package:flutter_test/flutter_test.dart';
import 'package:otolith_ring/ble/opus_bundle.dart';

void main() {
  test('TB2 tracks capture time despite wrap, missing frames and repeats', () {
    final link = AudioLink();
    final packet = [1, 0, 254, 2, 255, 255, 18, 128 + 20, 1, 4, 2, 5, 6];
    final first = AdaptiveBundle.parse(packet)!;
    expect(first.ptt, isTrue);
    expect(first.kbps, 20);
    expect(first.frames, [[4], [5, 6]]);
    expect(link.accept(first), 0);
    expect(link.backlog, 18);
    expect(link.accept(first), isNull);
    final next = AdaptiveBundle.parse([2, 0, 254, 1, 4, 0, 0, 16, 1, 3])!;
    expect(link.accept(next), 3);
    expect(link.missingFrames, 3);
    for (var i = 0; i < packet.length; i++) {
      expect(AdaptiveBundle.parse(packet.sublist(0, i)), isNull);
    }
    expect(AdaptiveBundle.parse([...packet, 0]), isNull);
    expect(decodeOpusBundle(packet), isNull);
  });

  test('priority follows audio duration, backlog and sustained recovery', () {
    final link = AudioLink();
    expect(link.measure(2000, 12800, talking: false), isTrue);
    expect(link.coverage, closeTo(0.4, 0.001));
    link.high = true;
    expect(link.measure(4000, 44800, talking: false), isTrue);
    expect(link.measure(34000, 524800, talking: false), isFalse);
    link.high = false;
    link.backlog = 15;
    expect(link.measure(36000, 556800, talking: false), isTrue);
    link.backlog = 0;
    expect(link.measure(38000, 588800, talking: true), isTrue);
  });

  test('normal 3-7 frame backlog lets high priority relax after 30 s', () {
    final link = AudioLink()..kbps = kAudioTopKbps;
    link.measure(0, 0, talking: false);
    link.high = true;
    var samples = 0;
    var relaxed = false;
    for (var t = 2000; t <= 40000; t += 2000) {
      samples += 2000 * 16;
      link.backlog = 3 + (t ~/ 2000) % 5; // 3..7, like a quiet link at 20 kbps
      link.high = link.measure(t, samples, talking: false);
      if (!link.high) relaxed = true;
    }
    expect(relaxed, isTrue);
    // a real congestion spike still pulls it back up
    link.backlog = 12;
    expect(link.measure(42000, samples + 32000, talking: false), isTrue);
  });

  test(
    'preserves VBR frame boundaries and byte order at sequence rollover',
    () {
      for (var n = 2; n <= 5; n++) {
        final frames = List.generate(n, (i) => List.filled(40 + i, 255 - i));
        final packet = [
          255,
          255,
          255,
          n,
          for (final f in frames) ...[f.length, ...f],
        ];
        expect(decodeOpusBundle(packet), frames);
        for (var i = 0; i < packet.length; i++) {
          expect(decodeOpusBundle(packet.sublist(0, i)), isNull);
        }
        expect(decodeOpusBundle([...packet, 1]), isNull);
      }
    },
  );

  test('rejects legacy, empty frames and invalid counts', () {
    for (final marker in [0, 1, 2]) {
      expect(decodeOpusBundle([0, 0, marker, 2, 1, 3, 1, 4]), isNull);
    }
    expect(decodeOpusBundle([0, 0, 255, 2, 0, 1, 4]), isNull);
    expect(decodeOpusBundle([0, 0, 255, 1, 1, 4]), isNull);
    expect(decodeOpusBundle([0, 0, 255, 6, ...List.filled(12, 1)]), isNull);
  });
}
